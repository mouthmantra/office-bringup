# The Soda layer

`soda-replay.patch` is Soda's wine-tkg userpatches (Bottles' Soda runner,
11.0-39-experimental; the Soda 11.0-39 runner was built from
https://github.com/bottlesdevs/wine, branch `soda`, commit `dcb4e370`) replayed onto
Valve's Proton Wine `66fd96e326cbc1ca2eb2a09b09b12deaf01f963e`.

How it was made:

```bash
tools/apply-userpatches.sh <wine checkout at 66fd96e3> <soda>/wine-tkg-userpatches \
    --skip tools/soda-skip.txt --log replay.log
```

The script applies the patches in wine-tkg's order with `git apply --3way` (GNU patch
with fuzz 2 as a fallback) and stops at the first conflict. Those were resolved by
hand and the run resumed with `--after`; the result was then exported as this single
patch (`git diff --cached --binary --full-index`). Generated files (server protocol
headers, Vulkan thunks, syscall tables, configure) are left out: `tools/build-wine.sh`
regenerates them.

`tools/soda-skip.txt` lists the Soda patches left out and why (msicu: Proton's prebuilt
ICU 68 DLLs replace it; wineopenxr: VR only; one xinput patch whose code Valve removed).
Our own patches, including the two msxml3 fixes and the ntdll break-in fix that were
replayed together with Soda's, are kept separately in `../patches/`.
