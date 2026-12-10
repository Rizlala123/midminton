# Midminton error tracker

Started 2026-12-10. This log records setup, terminal, code, and functional errors reported while working on Midminton on the target PC. Commands assume the project root unless stated otherwise.

For each future error reported for debugging, add an entry here. Update the existing entry if the same issue recurs or its status changes. Record the symptom, cause or current hypothesis, fix or next check, and verification status. Remove usernames, absolute paths, machine identifiers, credentials, and other private values before copying any output.

## 2026-12-10

### Setup rejects `UseMinimalHeader`

- **Symptom:** `setup.ps1` stopped with `A parameter cannot be found that matches parameter name 'UseMinimalHeader'.`
- **Cause:** Windows PowerShell 5.1 does not support that option on `Start-Transcript`.
- **Fix:** Commit `b4a7666` on `phase1` removed the option from `setup.ps1`. The script uses the default transcript header and still redacts the saved log.
- **Status:** The static check reproduced the failure before the change and passed afterward. The target-PC setup transcript later reported completion.

### Python environment-variable command fails in Command Prompt

- **Symptom:** Setting `MIDMINTON_PYTHON` returned `The filename, directory name, or volume label syntax is incorrect.`
- **Likely cause:** The prompt indicated Command Prompt, while `$env:` and `Resolve-Path` are PowerShell syntax.
- **Fix:** Open PowerShell and run this from the project root after the virtual environment exists.

  ```powershell
  $env:MIDMINTON_PYTHON = (Resolve-Path .\.venv\Scripts\python.exe).Path
  ```

- **Status:** The user reran the assignment in PowerShell without an error. Python worker startup was not verified by this check.

### PowerShell blocks `npm.ps1`

- **Symptom:** `npm run desktop` raised a `PSSecurityException` because PowerShell script execution was disabled.
- **Cause:** PowerShell resolved `npm` to the `npm.ps1` launcher, which the execution policy blocked.
- **Fix:** Run `npm.cmd run desktop` in the same PowerShell session so it inherits `MIDMINTON_PYTHON`.
- **Status:** The workaround reached Tauri on the target PC. Tauri then reported the Cargo issue below.

### Tauri cannot find Cargo

- **Symptom:** `npm.cmd run desktop` reached `tauri dev`, then failed to run `cargo metadata --no-deps --format-version 1` with `program not found`.
- **Likely cause:** Cargo was unavailable on the launch session's `PATH`. Whether Cargo was installed at the time of the failure was not confirmed.
- **Next check:** Run `Test-Path "$env:USERPROFILE\.cargo\bin\cargo.exe"`. If it returns `True`, run the commands below in the same PowerShell session.

  ```powershell
  $env:Path = "$env:USERPROFILE\.cargo\bin;$env:Path"
  cargo --version
  npm.cmd run desktop
  ```

  If it returns `False`, rerun `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1` to check the Rust prerequisite. After setup completes, open a new PowerShell window, set `MIDMINTON_PYTHON` again if needed, and retry.

- **Status:** Resolved for the reported PowerShell session. The target-PC output confirmed Cargo was installed, `cargo --version` worked after the PATH update, and Tauri began compiling Rust. A separate Vite watcher error stopped that launch.

### Vite crashes while watching a Rust build artifact

- **Symptom:** Tauri reported that `beforeDevCommand` exited with a nonzero status. The underlying Vite error was `EBUSY: resource busy or locked, watch` for a generated executable under `src-tauri/target/`.
- **Cause:** The Vite dev server tried to watch a generated Rust executable while Windows held it open during compilation.
- **Fix:** `vite.config.js` excludes `src-tauri` from Vite's watcher. Tauri continues to watch the Rust project.
- **Status:** Config checked locally. The desktop launch still needs a retry on the target PC using `npm.cmd run desktop`.
