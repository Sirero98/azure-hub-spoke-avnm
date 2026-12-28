# Azure Hub-and-Spoke with Virtual Network Manager (Terraform)

[![Terraform CI](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml/badge.svg)](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml)
[![IaC Security: Checkov](https://img.shields.io/badge/IaC_Security-Checkov_enforced-brightgreen)](https://github.com/Sirero98/azure-hub-spoke-avnm/actions/workflows/terraform-ci.yml)
[![Terraform](https://img.shields.io/badge/Terraform-%E2%89%A51.13-844FBA?logo=terraform&logoColor=white)](stacks/00-foundation/versions.tf)
[![AzureRM](https://img.shields.io/badge/AzureRM-~%3E5.8-0078D4?logo=microsoftazure&logoColor=white)](stacks/00-foundation/versions.tf)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Hub-and-spoke network on Azure where **Azure Virtual Network Manager (AVNM)** builds the peerings and routes, and **Azure Firewall** inspects all traffic between spokes, to on-premises and to the internet.
Four spokes are segmented into `prod` and `nonprod`, and a simulated on-premises site connects through a site-to-site VPN.
Everything is deployed with Terraform, split into independent stacks with remote state, and validated with an automated connectivity test.

## Reference

This project is a hands-on implementation of Microsoft's
[Hub-spoke network topology in Azure](https://learn.microsoft.com/azure/architecture/networking/architecture/hub-spoke)
reference architecture, built end to end with Terraform.

![Microsoft hub-spoke reference architecture](docs/images/microsoft-hub-spoke-reference.svg)

<sub>Diagram: Microsoft, from the Azure Architecture Center, licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).</sub>

Differences from the reference:

- **Prod / nonprod segmentation** enforced by firewall rules, with an explicit port exception.
- **Spoke routing managed by AVNM** (routing configuration). Only the GatewaySubnet has a classic route table, to keep on-premises traffic symmetric through the firewall.
- **Lab SKUs** (Firewall and Bastion Basic) and a **simulated on-premises site** over site-to-site VPN instead of ExpressRoute.

## Architecture (as built)

```mermaid
flowchart LR
    subgraph onprem["vnet-onprem 192.168.0.0/16 (simulated)"]
        vmop["vm-onprem"]
        gwop["VPN Gateway"]
    end

    subgraph hub["vnet-hub 10.100.0.0/16"]
        fw["Azure Firewall Basic<br/>10.100.2.4"]
        gwhub["VPN Gateway"]
        bas["Bastion"]
    end

    subgraph prod["ng-prod"]
        p1["vnet-prod-1<br/>10.101.0.0/16"]
        p2["vnet-prod-2<br/>10.102.0.0/16"]
    end

    subgraph nonprod["ng-nonprod"]
        n1["vnet-nonprod-1<br/>10.103.0.0/16"]
        n2["vnet-nonprod-2<br/>10.104.0.0/16"]
    end

    gwop <-->|"IPsec S2S"| gwhub
    gwhub -->|"GatewaySubnet UDR"| fw
    p1 & p2 & n1 & n2 <-->|"AVNM peering<br/>UDR 0.0.0.0/0 → firewall"| hub
```

| Traffic | Result | Why |
|---|---|---|
| prod ↔ prod, nonprod ↔ nonprod | ✅ Allowed | Through the firewall (no direct spoke peering) |
| prod ↔ nonprod | ❌ Denied | Firewall network rule, priority 200 |
| `vm-prod-1` → `vm-nonprod-1` TCP 8080 | ✅ Allowed | Explicit exception, priority 100 |
| Spokes ↔ on-premises | ✅ Allowed | VPN through the hub gateway; both directions pass the firewall (AVNM UDR + GatewaySubnet UDR) |
| Spokes → internet (HTTP/HTTPS) | ✅ Allowed | Firewall application rule |

## Repository structure

```
.github/         CI (fmt, validate, ShellCheck, Checkov + SARIF), OIDC ops workflow, Dependabot
config/          shared backend and variable files (*.example committed, real ones git-ignored)
modules/         reusable modules: spoke, vpn-gateway, linux-vm
scripts/         bootstrap, Terraform wrapper, deploy/destroy all stacks, connectivity tests
stacks/          one root module per layer, each with its own state
docs/            design decisions and screenshots
```

| Stack | Contents |
|---|---|
| [`00-foundation`](stacks/00-foundation) | Resource group, Log Analytics, Key Vault (ephemeral VPN pre-shared key via `value_wo`) |
| [`10-hub`](stacks/10-hub) | Hub VNet, Azure Firewall + policy, VPN Gateway ([`vpn-gateway`](modules/vpn-gateway)), Bastion, GatewaySubnet route table |
| [`20-firewall-rules`](stacks/20-firewall-rules) | IP Groups and data-driven firewall rule collections |
| [`30-spokes`](stacks/30-spokes) | Four spoke VNets (module [`spoke`](modules/spoke)) |
| [`40-avnm`](stacks/40-avnm) | Network Manager, network groups, connectivity, routing and deployments |
| [`50-onprem-sim`](stacks/50-onprem-sim) | Simulated on-premises VNet, VPN Gateway and S2S connections |
| [`60-test-vms`](stacks/60-test-vms) | One Ubuntu VM per network (module [`linux-vm`](modules/linux-vm)) with nginx on port 8080 |

## Usage

**Prerequisites:** Terraform ≥ 1.13, Azure CLI (`az login`), Owner on the subscription, an SSH key in `~/.ssh/id_ed25519.pub`.

```bash
# 1. Remote state (once). Derives a unique storage account name from your subscription ID
#    (override with TF_STATE_STORAGE_ACCOUNT=<name> if needed) and prints backend.hcl values.
./scripts/bootstrap-backend.sh

# 2. Configuration
cp config/backend.hcl.example   config/backend.hcl     # paste the output from step 1
cp config/common.tfvars.example config/common.tfvars   # subscription id, region
# Optional: copy stacks/<stack>/terraform.tfvars.example → terraform.tfvars to customize CIDRs/rules
# (otherwise tf.sh uses each stack's terraform.tfvars.example defaults automatically)

# 3. Deploy all stacks in order (asks for confirmation on each plan)
./scripts/deploy-all.sh

# 4. Validate the network behaviour
./scripts/test-connectivity.sh

# 5. Destroy everything except 00-foundation
./scripts/destroy-all.sh
```

To work on a single stack, [`scripts/tf.sh`](scripts/tf.sh) adds the backend key and shared variables:
`./scripts/tf.sh 10-hub plan`.

For passwordless CI/CD operations against Azure, [`.github/workflows/infra-ops.yml`](.github/workflows/infra-ops.yml) provides a manual `workflow_dispatch` pipeline (`plan`, `apply`, `test-connectivity`, `destroy`) authenticated via **GitHub OIDC** (`azure/login@v3`) against a `lab` GitHub Environment (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `TF_STATE_STORAGE_ACCOUNT`).

> The VPN gateways take 30–45 minutes to create. Stacks must be applied sequentially:
> changing the firewall policy while the firewall is being created can leave it in a failed state.

## Validation

[`scripts/test-connectivity.sh`](scripts/test-connectivity.sh) runs `curl` from inside each VM (`az vm run-command`, no SSH)
and compares the result with the expected firewall behaviour. Last run: **13/13 passed**.

On every push and pull request, [Terraform CI](.github/workflows/terraform-ci.yml) runs `ShellCheck` on `scripts/*.sh`,
`terraform fmt -check`, cached `terraform validate` across all 7 stacks and 3 modules, and an **enforced Checkov** security scan (`soft_fail: false`) that uploads SARIF results to GitHub Code Scanning (no Azure credentials needed).

| Test | Expected | Result |
|---|---|---|
| nginx listening on 8080 in all 5 VMs | ok | ✅ 5/5 |
| prod-1 → prod-2 :8080 | ok | ✅ |
| nonprod-1 → nonprod-2 :8080 | ok | ✅ |
| prod-1 → nonprod-1 :8080 (exception) | ok | ✅ |
| prod-2 → nonprod-1 :8080 | blocked | ✅ |
| nonprod-1 → prod-1 :8080 | blocked | ✅ |
| onprem → prod-1 :8080 | ok | ✅ |
| prod-1 → onprem :8080 | ok | ✅ |
| prod-1 → internet :443 | ok | ✅ |

The first run failed 3 tests and exposed two real issues, both fixed:
asymmetric routing for on-premises traffic (fixed with the GatewaySubnet route table)
and no internet access in the simulated office (needed by cloud-init to install nginx).

### Live Azure deployment evidence

| Peerings created by AVNM | Effective routes of a spoke VM (`0.0.0.0/0` & on-prem → firewall) |
|---|---|
| ![Hub peerings](docs/images/hub-peerings.png) | ![Effective routes](docs/images/effective-routes.png) |
| **Site-to-site IPsec VPN connected** | **Denied `prod ↔ nonprod` traffic in Azure Firewall logs** |
| ![VPN connected](docs/images/vpn-connected.png) | ![Firewall deny logs](docs/images/firewall-deny-logs.png) |

## Cost

Running the full lab costs **about €1/hour** (mostly Azure Firewall Basic, two VPN gateways and Bastion).
`00-foundation`, the VNets and the IP Groups cost practically nothing when idle.
Destroy the paid stacks after testing.

## Possible improvements

- Upgrade Azure Firewall from Basic to Standard/Premium to enable IDPS, Threat Intelligence deny mode and TLS inspection.
- Replace static site-to-site routing with BGP (`bgp_enabled = true`) over active-active VPN gateways.
- Add Private Endpoints + Azure DNS Private Resolver for Key Vault and state storage, paired with self-hosted VNet runners.

## Design decisions

See [docs/decisions.md](docs/decisions.md): stacks, cross-stack references, firewall policy, AVNM, secrets and lessons learned.

## License

[MIT](LICENSE). The Microsoft reference diagram is © Microsoft, licensed under CC BY 4.0.
