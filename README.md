# Azure Hub-and-Spoke with Virtual Network Manager (Terraform)

[![Terraform CI](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml/badge.svg)](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml)
[![IaC Security: Checkov](https://img.shields.io/badge/IaC_Security-Checkov_enforced-brightgreen)](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml)
[![Terraform](https://img.shields.io/badge/Terraform-%E2%89%A51.13-844FBA?logo=terraform&logoColor=white)](stacks/00-foundation/versions.tf)
[![AzureRM](https://img.shields.io/badge/AzureRM-~%3E5.8-0078D4?logo=microsoftazure&logoColor=white)](stacks/00-foundation/versions.tf)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Hub-and-spoke network on Azure built end to end with **7 isolated Terraform stacks**, where **Azure Virtual Network Manager (AVNM)** orchestrates peerings and user-defined routes, and **Azure Firewall** enforces east-west (`prod` / `nonprod`), hybrid (site-to-site IPsec VPN) and internet inspection.

[Architecture](#architecture-as-built) · [Layered Stacks](#layered-stacks--state-isolation) · [Security & DevSecOps](#security--devsecops-controls) · [Live Validation (13/13)](#validation) · [Usage](#usage) · [Cost & Teardown](#cost--teardown-model) · [Design Decisions](docs/decisions.md)

### Engineering highlights

- **7 isolated Terraform states (`00`–`60`)** decoupled via naming contracts and `data` lookups rather than `terraform_remote_state` ([decisions.md §1–§2](docs/decisions.md#1-independent-stacks-with-isolated-state)).
- **Firewall lifecycle separated from rule churn:** [`10-hub`](stacks/10-hub/firewall.tf) provisions the firewall and an empty Basic policy; [`20-firewall-rules`](stacks/20-firewall-rules/rules.tf) manages IP Groups and data-driven rule collections without risking gateway or firewall recreation.
- **Keyless state & ephemeral secrets:** remote state storage disables shared keys (`--allow-shared-key-access false` in [`bootstrap-backend.sh`](scripts/bootstrap-backend.sh)), live operations run via federated **GitHub OIDC** ([`infra-ops.yml`](.github/workflows/infra-ops.yml)), and the VPN PSK is generated with Terraform `ephemeral` + `value_wo` so it never enters `00-foundation.tfstate` ([`keyvault.tf`](stacks/00-foundation/keyvault.tf)).
- **Fail-closed, AZ-aware networking:** spoke subnets disable implicit Azure SNAT (`default_outbound_access_enabled = false` in [`modules/spoke`](modules/spoke/main.tf)), AVNM disables BGP route propagation so gateway `/16` routes cannot bypass the firewall via Longest Prefix Match ([`routing.tf`](stacks/40-avnm/routing.tf)), and gateways/PIPs enforce zone-redundant SKUs (`VpnGw1AZ`, Zones 1–3).
- **Blocking CI & zero-SSH live verification:** [`terraform-ci.yml`](.github/workflows/terraform-ci.yml) gates every push on `ShellCheck`, `terraform fmt`, cached `terraform validate` and enforced **Checkov + SARIF**, while [`test-connectivity.sh`](scripts/test-connectivity.sh) verifies 13 allow/deny paths from inside the VMs via `az vm run-command invoke`.

## Architecture (as built)

```mermaid
flowchart LR
    subgraph onprem["vnet-onprem 192.168.0.0/16 (simulated branch)"]
        vmop["vm-onprem (192.168.1.4)"]
        gwop["vpngw-onprem (VpnGw1AZ)"]
    end

    subgraph hub["vnet-hub 10.100.0.0/16"]
        gwhub["vpngw-hub (GatewaySubnet)"]
        fw["fw-hub Basic (10.100.2.4)"]
        bas["bas-hub Basic"]
    end

    subgraph prod["AVNM Group: ng-prod (default_outbound = false)"]
        p1["vnet-prod-1 (10.101.0.0/16)"]
        p2["vnet-prod-2 (10.102.0.0/16)"]
    end

    subgraph nonprod["AVNM Group: ng-nonprod (default_outbound = false)"]
        n1["vnet-nonprod-1 (10.103.0.0/16)"]
        n2["vnet-nonprod-2 (10.104.0.0/16)"]
    end

    vmop <--> gwop
    gwop <-->|"IPsec S2S"| gwhub
    gwhub -->|"rt-gateway-subnet UDR: 10.101-104.0.0/16"| fw
    fw -->|"System route: 192.168.0.0/16 via VNetGateway"| gwhub
    fw <-->|"AVNM peering + UDRs: 0.0.0.0/0 & 192.168.0.0/16 -> 10.100.2.4"| p1 & p2 & n1 & n2
```

Inside `rcg-hubspoke` (rule collection group priority `200`), Azure Firewall evaluates L4 Network collections in priority order before L7 Application collections:

| Flow | Collection (Priority) | Result | Why |
|---|---|---|---|
| `vm-prod-1` (`10.101.1.4`) → `vm-nonprod-1` (`10.103.1.4`) TCP 8080 | `allow-exceptions` (Net `100`) | ✅ Allowed | Explicit host exception evaluated before environment deny |
| `ipg-prod` ↔ `ipg-nonprod` (all ports/protocols) | `deny-prod-nonprod` (Net `200`) | ❌ Denied | Bidirectional segmentation logged to `AZFWNetworkRule` |
| `prod ↔ prod`, `nonprod ↔ nonprod`, `spokes ↔ ipg-onprem` | `allow-internal` (Net `300`) | ✅ Allowed | AVNM disables direct intra-group peering (`group_connectivity = None`); both VPN directions hairpin `10.100.2.4` |
| `ipg-prod`, `ipg-nonprod` → `*` (`HTTP:80`, `HTTPS:443`) | `allow-web-out` (App `400`) | ✅ Allowed | L7 internet egress (required by `cloud-init` to install `nginx`) |
| Any other spoke traffic | Implicit deny + `default_outbound = false` | ❌ Denied | Fail-closed: no default outbound SNAT if UDRs or rules omit a path |

<sub>Note on `.4` host addresses (`10.100.2.4`, `10.101.1.4`): Azure reserves `.0`–`.3` in every subnet, so single-NIC lab subnets allocate `.4` deterministically (`cidrhost(..., 4)` in [`40-avnm/locals.tf`](stacks/40-avnm/locals.tf)). Production workloads with multiple NICs would bind static private IPs or `/28` tier IP Groups.</sub>

<details>
<summary>Reference architecture (Microsoft Azure Architecture Center) & lab adaptations</summary>

<br/>

Hands-on Terraform implementation based on Microsoft's [Hub-spoke network topology in Azure](https://learn.microsoft.com/azure/architecture/networking/architecture/hub-spoke) reference architecture:

![Microsoft hub-spoke reference architecture](docs/images/microsoft-hub-spoke-reference.svg)

<sub>Diagram: © Microsoft, Azure Architecture Center, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).</sub>

Key adaptations in this repository:
- **Prod / nonprod segmentation** enforced by data-driven firewall IP Groups, with an explicit TCP 8080 host exception.
- **Spoke routing managed by AVNM** (`Routing` configuration). Only `GatewaySubnet` uses a classic route table, required to keep inbound on-premises traffic symmetric through `fw-hub`.
- **Cost-optimized lab SKUs** (Firewall Basic, Bastion Basic, `VpnGw1AZ`) and a **simulated branch office** over IPsec site-to-site VPN instead of ExpressRoute.

</details>

## Layered stacks & state isolation

```text
.github/         CI (fmt, validate, ShellCheck, Checkov + SARIF), OIDC ops workflow, Dependabot
config/          shared backend and variable files (*.example committed, real ones git-ignored)
modules/         reusable modules with input validation contracts: spoke, vpn-gateway, linux-vm
scripts/         idempotent backend bootstrap, stack wrapper, ordered deploy/destroy, connectivity tests
stacks/          7 independent root modules, each with its own remote state key
docs/            architecture decision records, trade-offs, lessons learned and portal evidence
```

| Stack | Contents |
|---|---|
| [`00-foundation`](stacks/00-foundation) | Resource group, Log Analytics (`daily_quota_gb = 1`), RBAC Key Vault (ephemeral VPN PSK via `value_wo`) |
| [`10-hub`](stacks/10-hub) | Hub VNet, Azure Firewall + empty policy + `Dedicated` diagnostics, VPN Gateway ([`vpn-gateway`](modules/vpn-gateway)), Bastion, `GatewaySubnet` UDR |
| [`20-firewall-rules`](stacks/20-firewall-rules) | IP Groups (`prod`, `nonprod`, `onprem`) and data-driven network/application rule collections |
| [`30-spokes`](stacks/30-spokes) | Four fail-closed spoke VNets via module [`spoke`](modules/spoke) (`default_outbound_access_enabled = false`) |
| [`40-avnm`](stacks/40-avnm) | Network Manager, `ng-prod` / `ng-nonprod` groups, hub-spoke connectivity, UDR routing and triggered deployments |
| [`50-onprem-sim`](stacks/50-onprem-sim) | Simulated branch VNet (local internet breakout), `VpnGw1AZ`, local network gateways and bidirectional S2S connections |
| [`60-test-vms`](stacks/60-test-vms) | Five private Ubuntu 24.04 VMs via module [`linux-vm`](modules/linux-vm), bootstrapping `nginx` on `:8080` via `cloud-init` |

```mermaid
flowchart LR
    s00["00-foundation"] --> s10["10-hub"] & s30["30-spokes"]
    s10 --> s20["20-firewall-rules"] & s40["40-avnm"] & s50["50-onprem-sim"]
    s30 --> s40
    s00 -.->|"KV PSK lookup"| s50
    s20 & s40 & s50 -->|"Egress + VPN active"| s60["60-test-vms"]
```

- **Deploy order ([`deploy-all.sh`](scripts/deploy-all.sh)):** `00 → 10 → 20 → 30 → 40 → 50 → 60`. `60-test-vms` runs last so `cloud-init` can fetch `nginx` through the firewall (`20` + `40`) on first boot.
- **Teardown order ([`destroy-all.sh`](scripts/destroy-all.sh)):** `60 → 50 → 40 → 20 → 30 → 10`. `20-firewall-rules` is destroyed *before* `30-spokes` so `rcg-hubspoke` detaches from `fwpol-hub` early, giving Azure's Firewall Policy lock time to settle before `10-hub` deletes `fw-hub`. `00-foundation` is kept warm at ~€0.00/h.

## Security & DevSecOps controls

| Area | Implementation |
|---|---|
| **Fail-closed spoke routing** | Spoke subnets set `default_outbound_access_enabled = false`; AVNM disables gateway route propagation (`bgp_route_propagation_enabled = false`) and routes both `0.0.0.0/0` and `192.168.0.0/16` to `10.100.2.4`. |
| **Keyless state backend** | [`bootstrap-backend.sh`](scripts/bootstrap-backend.sh) disables Storage Account shared keys (`--allow-shared-key-access false`), enforces TLS 1.2, blob versioning and 30-day soft delete, and authenticates purely via Entra ID RBAC (`use_azuread_auth = true`). |
| **Ephemeral VPN secret** | [`00-foundation/keyvault.tf`](stacks/00-foundation/keyvault.tf) generates the 32-char PSK with `ephemeral "random_password"` and writes to RBAC Key Vault via `value_wo` (`value_wo_version = 1`, 365-day `time_offset` expiry), keeping `00-foundation.tfstate` secret-free. |
| **Blocking CI & SARIF hygiene** | [`terraform-ci.yml`](.github/workflows/terraform-ci.yml) enforces `ShellCheck`, `terraform fmt -check`, cached `terraform validate` and blocking **Checkov** (`soft_fail: false`). Documented lab/platform `#checkov:skip` rules are filtered via `jq` before `upload-sarif` so suppressed checks do not create false-positive alerts in GitHub Code Scanning. |
| **State-safe OIDC operations** | [`infra-ops.yml`](.github/workflows/infra-ops.yml) authenticates via federated GitHub OIDC (`azure/login@v3`), enforces `cancel-in-progress: false` to prevent mid-apply blob lease corruption, generates ephemeral runner SSH keys on the fly, and gates `destroy` behind typed confirmation. |
| **Supply-chain maintenance** | [`dependabot.yml`](.github/dependabot.yml) groups weekly updates across GitHub Actions and all 10 Terraform stack/module directories; multi-OS provider hashes (`darwin_arm64`, `linux_amd64`, `windows_amd64`) are locked. |

## Validation

[`scripts/test-connectivity.sh`](scripts/test-connectivity.sh) executes `curl` from inside each private VM over the Azure control plane (`az vm run-command invoke`, zero public IPs, zero inbound SSH) and checks both allowed and blocked paths. Last live run: **13/13 passed**.

| Test | Expected | Result |
|---|---|---|
| `nginx` listening on `:8080` in all 5 VMs | `ok` | ✅ 5/5 |
| `prod-1` → `prod-2` `:8080` (same environment via firewall) | `ok` | ✅ |
| `nonprod-1` → `nonprod-2` `:8080` (same environment via firewall) | `ok` | ✅ |
| `prod-1` → `nonprod-1` `:8080` (priority 100 host exception) | `ok` | ✅ |
| `prod-2` → `nonprod-1` `:8080` (priority 200 cross-env deny) | `blocked` | ✅ |
| `nonprod-1` → `prod-1` `:8080` (priority 200 cross-env deny) | `blocked` | ✅ |
| `onprem` → `prod-1` `:8080` (S2S VPN + `GatewaySubnet` UDR) | `ok` | ✅ |
| `prod-1` → `onprem` `:8080` (AVNM `192.168.0.0/16` UDR + S2S VPN) | `ok` | ✅ |
| `prod-1` → `https://www.microsoft.com` `:443` (priority 400 L7 egress) | `ok` | ✅ |

The first run failed 3 of 13 checks and exposed two real defects that static review missed:
1. **Asymmetric hybrid routing:** inbound `on-prem → spoke` packets bypassed `fw-hub` over the hub-spoke VNet peering while return `SYN-ACK`s went through `fw-hub` and were dropped as out-of-state TCP (fixed with [`rt-gateway-subnet`](stacks/10-hub/routing.tf)).
2. **Simulated branch bootstrap:** `vm-onprem` had no internet path for `cloud-init` to install `nginx` (fixed by enabling local outbound breakout on [`vnet-onprem`](stacks/50-onprem-sim/network.tf)).

### Live Azure deployment evidence

**1. Hub peerings provisioned and synchronized by AVNM (`ANM_*`)**
![Hub peerings](docs/images/hub-peerings.png)

**2. Effective routes on `nic-vm-prod-1`: default internet route invalidated; `0.0.0.0/0` and `192.168.0.0/16` steered to `10.100.2.4`**
![Effective routes](docs/images/effective-routes.png)

**3. Site-to-site IPsec VPN tunnel (`cn-hub-to-onprem`) connected with active bidirectional traffic**
![VPN connected](docs/images/vpn-connected.png)

**4. Blocked `prod ↔ nonprod` flows recorded in dedicated Log Analytics table `AZFWNetworkRule`**
![Firewall deny logs](docs/images/firewall-deny-logs.png)

<details>
<summary>KQL query used on dedicated table <code>AZFWNetworkRule</code></summary>

Because [`10-hub/diagnostics.tf`](stacks/10-hub/diagnostics.tf) configures `log_analytics_destination_type = "Dedicated"`, firewall hits land in resource-specific tables rather than legacy `AzureDiagnostics`:

```kusto
AZFWNetworkRule
| where Action == "Deny"
| project
    TimeGenerated,
    SourceIp,
    DestinationIp,
    DestinationPort,
    Protocol,
    Action,
    RuleCollection,
    Rule
| order by TimeGenerated desc
```

</details>

## Usage

**Prerequisites:** Terraform ≥ 1.13, Azure CLI (`az login`), an SSH public key at `~/.ssh/id_ed25519.pub`, and `Owner` on the target subscription (or least-privilege `Contributor` + `Role Based Access Control Administrator`, required because `bootstrap-backend.sh` and `00-foundation` create data-plane RBAC assignments for Storage and Key Vault).

```bash
# 1. Remote state (once). Derives a unique storage account name from your subscription ID
#    (override with TF_STATE_STORAGE_ACCOUNT=<name> if needed) and prints backend.hcl values.
./scripts/bootstrap-backend.sh

# 2. Local configuration (git-ignored)
cp config/backend.hcl.example   config/backend.hcl     # paste storage account & subscription ID
cp config/common.tfvars.example config/common.tfvars   # subscription ID & Azure region
# Optional: copy stacks/<stack>/terraform.tfvars.example → terraform.tfvars to customize CIDRs/rules
# (otherwise tf.sh loads each stack's terraform.tfvars.example defaults automatically)

# 3. Deploy all stacks in dependency order
./scripts/deploy-all.sh

# 4. Run the 13-check zero-SSH connectivity matrix
./scripts/test-connectivity.sh

# 5. Destroy paid stacks (keeps 00-foundation warm at ~EUR 0/h)
./scripts/destroy-all.sh
# Full decommission (optional): ./scripts/tf.sh 00-foundation destroy && az group delete -n rg-tfstate --yes
```

Single-stack workflow via [`scripts/tf.sh`](scripts/tf.sh): `./scripts/tf.sh 10-hub plan`.
Remote CI/CD workflow via [`.github/workflows/infra-ops.yml`](.github/workflows/infra-ops.yml): configure `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` and `TF_STATE_STORAGE_ACCOUNT` in the `lab` GitHub Environment and trigger `plan`, `apply`, `test-connectivity` or `destroy` over OIDC.

> VPN gateways take 30–45 minutes to provision. Apply stacks sequentially: modifying `fwpol-hub` while `fw-hub` is still provisioning can leave the resource in a failed state.

## Cost & teardown model

| Resource (Stack) | SKU / Count | Est. Hourly (West Europe) | Cost & Lifecycle Control |
|---|---|---|---|
| Azure Firewall ([`10-hub`](stacks/10-hub)) | `Basic` (`AZFW_VNet`, Zones 1–3) | ~€0.37/h | ~65% cheaper than `Standard`; rules decoupled in `20` |
| VPN Gateways ([`10-hub`](stacks/10-hub), [`50-onprem-sim`](stacks/50-onprem-sim)) | `VpnGw1AZ` × 2 | ~€0.36/h | Lowest non-deprecated AZ SKU (`endswith(sku, "AZ")` validated) |
| Azure Bastion ([`10-hub`](stacks/10-hub)) | `Basic` × 1 | ~€0.18/h | Avoids public IPs across all 5 test VMs |
| Test VMs & Public IPs ([`60`](stacks/60-test-vms), [`10`](stacks/10-hub), [`50`](stacks/50-onprem-sim)) | `Standard_B1s` × 5 + 5 Standard PIPs | ~€0.07/h | Burstable VMs + `Standard_LRS` OS disks |
| Foundation ([`00-foundation`](stacks/00-foundation) + `rg-tfstate`) | Key Vault Standard, LAW, LRS Blob | < €0.01/h | `daily_quota_gb = 1` hard ingestion cap; **kept** by `destroy-all.sh` |
| **Total active lab** | **All 7 stacks deployed** | **~€0.98/h** | **Drops to ~€0.00/h idle after `./scripts/destroy-all.sh`** |

## Design decisions & lessons learned

Full architecture decision records and post-deployment lessons live in **[docs/decisions.md](docs/decisions.md)**:

- **Symmetric hybrid routing & LPM ([decisions.md §4](docs/decisions.md#4-avnm-for-spoke-connectivity-and-symmetric-hybrid-routing)):** packet-by-packet walkthrough of why `bgp_route_propagation_enabled = false` on AVNM + classic UDRs on `GatewaySubnet` are both required so neither VPN direction bypasses `fw-hub`.
- **Ephemeral secret boundary ([decisions.md §5](docs/decisions.md#5-vpn-pre-shared-key)):** keeping `00-foundation.tfstate` secret-free with `ephemeral` + `value_wo`, and why `azurerm_virtual_network_gateway_connection` in `azurerm ~> 5.8` still requires reading `shared_key` in `50-onprem-sim`.
- **Zero-downtime state refactoring ([decisions.md — Lessons learned](docs/decisions.md#lessons-learned)):** recovering orphaned hub resources with `import` blocks during stack splitting, handling lingering Azure diagnostic settings, and governing Checkov exceptions ([decisions.md §7](docs/decisions.md#7-policy-as-code-enforcement-and-governed-exceptions)).

## Possible improvements

- Upgrade Azure Firewall from Basic to Standard/Premium to enable IDPS, Threat Intelligence deny mode and TLS inspection.
- Replace static site-to-site CIDR lists with BGP (`bgp_enabled = true`) over active-active VPN gateways and Azure Policy dynamic AVNM group membership.
- Add Private Endpoints + Azure DNS Private Resolver for Key Vault and state storage, paired with self-hosted VNet runners.

## License

[MIT](LICENSE). The Microsoft reference diagram is © Microsoft, licensed under CC BY 4.0.
