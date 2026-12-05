# Disabled upstream workflows

These workflows were inherited from Shiroko-NapCat and depend on infrastructure that
no longer exists (zhonghehui-team release repositories, `NAPCAT_BUILD` secrets, the old
Docs/Docker/Installer repos). They are kept for reference but moved out of
`.github/workflows/` so they do not run accidentally.

Currently active: `build-ci.yml` (typecheck, test, build artifacts on push to
`main`).

Re-enable only after the corresponding repositories and secrets exist under the
new organization, then update the repository names and secrets inside each
workflow.
