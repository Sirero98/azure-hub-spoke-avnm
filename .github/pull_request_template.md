## Summary

<!-- Short description of what changed and why -->

## Affected layers

- [ ] `00-foundation`
- [ ] `10-hub`
- [ ] `20-firewall-rules`
- [ ] `30-spokes`
- [ ] `40-avnm`
- [ ] `50-onprem-sim`
- [ ] `60-test-vms`
- [ ] `modules/` / `scripts/` / `.github/`

## Verification

- [ ] `terraform fmt -recursive -check` passes
- [ ] `terraform validate` passes on modified stacks/modules
- [ ] Checkov passes (`soft_fail: false`) or trade-offs are documented inline
- [ ] Live lab tested with `./scripts/test-connectivity.sh` *(if network/firewall rules changed)*
