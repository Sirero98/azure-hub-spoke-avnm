# Design decisions

Short records of the main architectural decisions: context, what was decided, trade-offs and direct links to the implementation.

## 1. Independent stacks with isolated state

**Context.** A single root module would put foundation, hub gateways, firewall rules and test VMs in one state: every plan refreshes everything, 40-minute gateways sit in the blast radius of routine edits, and one mistake can affect the whole environment.

**Decision.** One stack per lifecycle layer (`00`–`60`), each isolated under its own state key (`hubspoke/<stack>.tfstate`) in the same hardened Azure Storage backend (Entra ID data-plane RBAC, shared keys disabled, TLS 1.2, blob versioning and 30-day soft delete).

**Consequences.** Smaller blast radius, faster plans and clean partial teardown (`destroy-all.sh` destroys `60` → `10` while keeping `00-foundation`). Stacks must be applied in dependency order and need an explicit cross-stack contract (see 2).

**Implementation:** [`scripts/bootstrap-backend.sh`](../scripts/bootstrap-backend.sh) · [`scripts/tf.sh`](../scripts/tf.sh) · [`scripts/deploy-all.sh`](../scripts/deploy-all.sh) · [`scripts/destroy-all.sh`](../scripts/destroy-all.sh)

## 2. Cross-stack references by naming convention, not remote state

**Context.** `terraform_remote_state` couples consumers to another stack's internal outputs and requires granting read access to the producer's entire state file.

**Decision.** Stacks discover upstream resources through **read-only `data` sources and deterministic names** (`vnet-hub`, `fwpol-hub`, `pip-vpngw-hub`). Because the Key Vault name carries a 4-character random suffix, downstream stacks locate it by resource type within the resource group via `data "azurerm_resources"`.

**Consequences.** Zero state-to-state coupling. The naming convention acts as an explicit contract: renaming an upstream resource fails safely at `terraform plan` read time rather than silently mutating state.

**Implementation:** [`stacks/20-firewall-rules/data.tf`](../stacks/20-firewall-rules/data.tf) · [`stacks/40-avnm/data.tf`](../stacks/40-avnm/data.tf) · [`stacks/50-onprem-sim/data.tf`](../stacks/50-onprem-sim/data.tf)

## 3. Firewall policy in the hub, rules in their own stack

**Context.** Azure Firewall requires an attached Firewall Policy at creation time, whereas IP Groups and rule collections change far more frequently than hub networking.

**Decision.** `10-hub` creates an empty Basic policy (`fwpol-hub`) attached to `fw-hub`. `20-firewall-rules` looks up that policy and manages a single rule collection group (`rcg-hubspoke`) whose network rules and IP Groups are data-driven from `tfvars` via nested `dynamic` blocks. On teardown, `destroy-all.sh` destroys `20-firewall-rules` *before* `30-spokes` so Azure's policy detachment lock settles well before `10-hub` deletes `fw-hub`.

**Consequences.** Rule edits never touch `10-hub` state, and adding or modifying a rule means editing data (`tfvars`), not HCL resource blocks.

**Implementation:** [`stacks/10-hub/firewall.tf`](../stacks/10-hub/firewall.tf) · [`stacks/20-firewall-rules/rules.tf`](../stacks/20-firewall-rules/rules.tf) · [`stacks/20-firewall-rules/terraform.tfvars.example`](../stacks/20-firewall-rules/terraform.tfvars.example)

## 4. AVNM for spoke connectivity and symmetric hybrid routing

**Context.** Four spokes require eight VNet peerings and four route tables, and hub gateway transit (`use_hub_gateway = true`) introduces two classic Azure routing pitfalls: Longest-Prefix-Match (LPM) bypass from spokes to on-premises, and asymmetric return paths from on-premises to spokes.

**Decision.** AVNM manages two network groups (`ng-prod`, `ng-nonprod`, static members), a hub-and-spoke connectivity configuration (`group_connectivity = "None"` so intra-group spoke traffic still traverses `fw-hub`), and a routing configuration with **`bgp_route_propagation_enabled = false`** that injects explicit UDRs for both `0.0.0.0/0` and `192.168.0.0/16` → `10.100.2.4`. Disabling gateway route propagation prevents `vpngw-hub` from injecting a `/16` `VirtualNetworkGateway` route that would beat `0.0.0.0/0` via LPM and bypass the firewall.

On the hub side, **`GatewaySubnet` receives a classic route table** (`rt-gateway-subnet` in `10-hub`, with `bgp_route_propagation_enabled = true` as required by Azure) containing `/16` UDRs for every spoke → `10.100.2.4`, while `AzureFirewallSubnet` intentionally has no UDR so `fw-hub` routes return traffic back to `vpngw-hub` via Azure's `VirtualNetworkGateway` system route:

```mermaid
sequenceDiagram
    participant OP as "vm-onprem (192.168.1.4)"
    participant GW as "vpngw-hub (GatewaySubnet)"
    participant FW as "fw-hub (10.100.2.4)"
    participant SP as "vm-prod-1 (10.101.1.4)"

    OP->>GW: "1. TCP SYN -> 10.101.1.4 (IPsec tunnel)"
    GW->>FW: "2. UDR rt-gateway-subnet overrides VNetPeering -> 10.100.2.4"
    FW->>SP: "3. Rule allow-internal (prio 300) -> Hub-Spoke peering"
    SP->>FW: "4. SYN-ACK -> AVNM UDR 192.168.0.0/16 -> 10.100.2.4 (BGP prop off)"
    FW->>GW: "5. Stateful match -> System route 192.168.0.0/16 -> VirtualNetworkGateway"
    GW->>OP: "6. IPsec tunnel return (symmetric stateful flow)"
```

**Consequences.** AVNM eliminates $O(N)$ peering and per-spoke route-table resources. Because AVNM configurations only take effect in the data plane when committed, deployments are modelled explicitly with `azurerm_network_manager_deployment` (`triggers` hashing both `var.spokes` and `local.fw_routes`). Because this lab uses static CIDR lists instead of BGP and Azure Policy dynamic group membership, adding a new spoke CIDR still requires updating the static address lists in `10-hub` (`spoke_address_spaces`), `20-firewall-rules` (`ip_groups`) and `50-onprem-sim` (`azure_address_spaces`).

**Implementation:** [`stacks/40-avnm/avnm.tf`](../stacks/40-avnm/avnm.tf) · [`stacks/40-avnm/routing.tf`](../stacks/40-avnm/routing.tf) · [`stacks/40-avnm/deployments.tf`](../stacks/40-avnm/deployments.tf) · [`stacks/10-hub/routing.tf`](../stacks/10-hub/routing.tf)

## 5. VPN pre-shared key

**Context.** Both IPsec connections share the same pre-shared key, which must never live in Git nor persist in the long-lived foundation state.

**Decision.** `00-foundation` generates the 32-character key in memory using Terraform `ephemeral "random_password"` (`hashicorp/random ~> 3.7`) and writes it into an Entra ID RBAC Key Vault via the write-only `value_wo` argument (`value_wo_version = 1`), alongside an explicit `content_type` and drift-free 1-year `time_offset` `expiration_date`. `50-onprem-sim` reads the secret from Key Vault when building the IPsec connections.

**Consequences.** The secret never touches Git and **never enters `00-foundation.tfstate`** (the permanent state retained by `destroy-all.sh`). **Current provider boundary:** in `hashicorp/azurerm ~> 5.8`, `azurerm_virtual_network_gateway_connection` only exposes `shared_key` (not `shared_key_wo`), so `50-onprem-sim.tfstate` still records the value while the simulated branch is deployed. This is mitigated by Entra ID-only state storage (`--allow-shared-key-access false`) and by destroying `50-onprem-sim` after testing.

**Implementation:** [`stacks/00-foundation/keyvault.tf`](../stacks/00-foundation/keyvault.tf) · [`stacks/50-onprem-sim/data.tf`](../stacks/50-onprem-sim/data.tf) · [`stacks/50-onprem-sim/connections.tf`](../stacks/50-onprem-sim/connections.tf)

## 6. Automated zero-SSH connectivity tests

**Context.** A clean `terraform apply` proves that Azure resources exist, not that routes and firewall priorities behave as designed.

**Decision.** `scripts/test-connectivity.sh` runs `curl` from inside each VM via `az vm run-command invoke` (no public IPs on VMs, no SSH keys needed at test time, no Bastion tunnel setup) and asserts both `ok` and `blocked` outcomes across 13 paths. It returns a non-zero exit code on any mismatch and streams a Markdown report into `$GITHUB_STEP_SUMMARY` when triggered from `infra-ops.yml`.

**Consequences.** Network segmentation and routing symmetry are verifiable with one command. `RunShellScript` calls take ~20–40 s per invocation over the Azure control plane, so the full suite runs in ~5 minutes.

**Implementation:** [`scripts/test-connectivity.sh`](../scripts/test-connectivity.sh) · [`.github/workflows/infra-ops.yml`](../.github/workflows/infra-ops.yml)

## 7. Policy-as-code enforcement and governed exceptions

**Context.** Running Checkov with `soft_fail: true` turns security scanning into advisory noise that reviewers ignore, whereas blindly enabling every rule breaks either lab FinOps constraints (Basic SKUs) or Azure platform constraints (`AzureFirewallSubnet` forbids NSGs; `az vm run-command` requires VM extension operations).

**Decision.** `terraform-ci.yml` runs Checkov as a hard gate (`soft_fail: false`) and uploads SARIF to GitHub Code Scanning. Actionable findings (`content_type`, `expiration_date`) are remediated in HCL; intentional lab or platform exceptions carry an inline `#checkov:skip=<ID>:<justification>` comment on the resource and are filtered from `results.sarif` via `jq` so suppressed checks do not register as open alerts in GitHub's Security tab.

**Consequences.** Any new unsuppressed misconfiguration fails CI immediately and surfaces in GitHub Code Scanning, while architectural trade-offs remain auditable next to the HCL they govern.

**Implementation:** [`.github/workflows/terraform-ci.yml`](../.github/workflows/terraform-ci.yml) · [`stacks/00-foundation/keyvault.tf`](../stacks/00-foundation/keyvault.tf) · [`stacks/10-hub/firewall.tf`](../stacks/10-hub/firewall.tf) · [`modules/linux-vm/main.tf`](../modules/linux-vm/main.tf)

## Lab trade-offs

- **Basic SKUs** (Firewall, Bastion) and `daily_quota_gb = 1` on Log Analytics (`Dedicated` resource tables) keep active run cost near **€0.98/h**. Production would use Firewall Standard/Premium (IDPS, Threat Intelligence deny mode, TLS inspection).
- **Single region**, static S2S routing (no BGP) and single active-standby `VpnGw1AZ` instances (zone-redundant SKU enforced by variable validation).
- **Public control/data plane on Key Vault and state storage** gated strictly by Entra ID RBAC (`purge_protection_enabled = false` on Key Vault so temporary lab vaults can be purged cleanly). Production would add Private Endpoints, Azure DNS Private Resolver, purge protection and self-hosted VNet runners.
- **Simulated branch office** (`50-onprem-sim`) lives in the same subscription, so both S2S connection resources sit in one stack and `vnet-onprem` enables `default_outbound_access_enabled = true` to model local ISP breakout (unlike spoke subnets, which enforce `default_outbound_access_enabled = false`).

## Lessons learned

- **Asymmetric routing.** Traffic from on-premises reached the spokes directly over VNet peering while return packets traversed the firewall and were dropped as out-of-state TCP. Static code review missed it; `test-connectivity.sh` caught it immediately. Fixed with `rt-gateway-subnet`.
- **Partially failed applies.** When a long-running Azure gateway or firewall operation fails mid-flight, the resource can exist in Azure without being recorded in Terraform state, causing the next apply to fail with "already exists". Inspect the resource first: `import` it if healthy, delete it if `Failed`. Sequential stack execution avoids concurrent policy lock contention.
- **Leftover diagnostic settings.** Azure Monitor diagnostic settings are not always garbage-collected immediately when a target resource is recreated with the same ARM ID, requiring `terraform import` when reattaching to a previous lab name.
- **Moving resources across states.** While splitting a monolithic state into layered stacks, removing the hub from the old state before verifying `terraform state list` in the destination briefly orphaned 5 resources. The discrepancy was caught during `plan` review (8 additions instead of 3) and recovered cleanly with `import` blocks and zero downtime. Rule since then: always confirm destination state ownership before evaluating `removed` blocks in the source.
