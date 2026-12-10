# Target-PC prerequisites, setup and models

Date: 12 November 2026. Execute these steps **only on the testing PC**. No setup or testing was performed on the authoring PC. Paths below are examples; open PowerShell in your copied project's root, including when its path contains spaces.

## One-script setup

Switch to the phase1 branch and pull it on the testing PC, then run the script from the checkout root. Windows App Installer (WinGet) is needed only if a WinGet-managed prerequisite is missing. Windows may ask for administrator approval to install system tools. If an installer requires restarting Windows, restart and run the same command again.

```powershell
git fetch origin
git switch phase1
git pull --ff-only origin phase1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1
```

Add -Launch to open the app at the end. The execution policy argument applies to this PowerShell process. Automatic setup uses CPU ONNX Runtime for a new environment and reuses an existing GPU environment that already has its GPU runtime installed. CUDA drivers and libraries remain optional. Rust project dependencies resolve during the first launch or build.

A rerun checks for an existing Python environment, compatible installed packages, npm dependencies, generated icons, the Windows toolchain, model files and their manifests. It skips completed steps and reuses its previous model choices. It can reuse the official YOLOX ONNX file, TrackNet checkpoint or ZIP already under models/local. If CUDA was set up in a different virtual environment, keep using the manual GPU instructions below.

| Model | Official download | What it does |
|---|---|---|
| YOLOX-tiny, 416×416 | [YOLOX ONNX release asset](https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx) | Finds people in video frames so Midminton can suggest and track the roster. |
| TrackNetV3 | [Official checkpoint archive](https://github.com/qaz812345/TrackNetV3#inference) | Uses consecutive frames to locate the shuttle. Setup extracts TrackNet_best.pt and converts it to ONNX locally. |

If Google Drive limits the automated download, download the ZIP linked by the official TrackNetV3 instructions and pass its path. If you already prepared compatible models in another folder, pass their generated JSON manifests instead.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -TrackNetArchive 'D:\Downloads\TrackNetV3_ckpts.zip'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -PersonManifest 'D:\Models\yolox_tiny.json' -ShuttleManifest 'D:\Models\tracknet.json' -Launch
```

Setup saves model defaults under models/local. New projects pick them up automatically in the development desktop app. On an existing project, fields without a model selection pick up the defaults. Save match setup to keep those selections with the project. Explicit per-project selections take precedence. After the shuttle model is selected, prepare the video proxy with the app's **Prepare video** button before running **Analyse locally**. For an installed build, use the manual model selection buttons.

### Redacted setup log

Setup captures PowerShell output and native command output in a temporary local transcript, then writes the latest run's redacted output to setup-logs/target-pc.txt, including failures. Lines containing absolute paths or recognizable credential markers are replaced with a redaction marker. The full transcript remains in your temporary directory. Visual Studio's installer window is separate from the terminal transcript. When using -Launch, close the app before looking for the finished transcript.

Review the redacted copy before publishing it. After review, commit that file on the testing PC. Each run updates the same file, so commit the run you want to keep before another invocation.

```powershell
git add -- setup-logs/target-pc.txt
git commit -m "docs: record redacted target-PC setup output" -- setup-logs/target-pc.txt
git push origin phase1
```

## Manual setup reference

## Required software and hardware

- Windows 10/11 x64, current stable Rust MSVC toolchain, Microsoft C++ Build Tools with Desktop development with C++, and WebView2. Follow [Tauri Windows prerequisites](https://v2.tauri.app/start/prerequisites/#windows). C++ tools are build prerequisites, not inference libraries.
- Node.js >=22.12 (an actively supported Node LTS meeting this minimum is preferred), npm, Git and Python **3.11 or 3.12 x64**. The code declares >=3.11; future Python versions need wheel-compatibility validation.
- FFmpeg and ffprobe on PATH, built with libx264; HDR also requires zscale/tonemap support. Use [official FFmpeg download links](https://ffmpeg.org/download.html); review redistribution terms before bundling.
- Import requires video-stream duration metadata (or a Matroska DURATION tag). If neither is present, remux to MP4 first; container duration alone can include an unrelated audio tail and is not accepted as video length.
- Target: RTX 3050 4 GB VRAM, 16 GB RAM, enough free disk for toolchains, environments, models, proxy and export. Start with at least 15 GB free for setup and trial recordings, then measure actual use. No guaranteed throughput is claimed.
- First-time internet for dependencies/weights; no API account/key or paid service is required. GPU is optional; manual scoring/export do not need a model.

## CPU-first environment

```powershell
py -3.11 -m venv .venv
.\.venv\Scripts\python.exe -m pip install --upgrade pip
.\.venv\Scripts\python.exe -m pip install -e ".\python[vision,export,test]"
.\.venv\Scripts\python.exe .\tools\prepare_icons.py
npm install
$env:MIDMINTON_PYTHON = (Resolve-Path .\.venv\Scripts\python.exe).Path
ffmpeg -version
ffprobe -version
rustc --version
node --version
```

If Python 3.12 is selected, use `py -3.12` consistently instead. `MIDMINTON_PYTHON` lasts for this terminal and apps launched from it. For an installed app, set the variable for your user or launch the installed executable from a terminal that sets it. Set it to the executable path only, without extra arguments or literal quote characters.

Optional GPU alternative: in a **separate clean environment**, install `python[gpu,export,test]` instead of `python[vision,export,test]`. Do not install `onnxruntime` and `onnxruntime-gpu` together: both expose the same module. Follow the current [ONNX Runtime CUDA/cuDNN compatibility matrix](https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html#requirements). Confirm the CUDA provider actually loads on this laptop. Merely seeing an NVIDIA GPU or installing Ollama is insufficient.

```powershell
# GPU alternative, only in its own clean virtualenv:
.\.venv\Scripts\python.exe -m pip install -e ".\python[gpu,export,test]"
.\.venv\Scripts\python.exe -c "import onnxruntime as o; print(o.__version__, o.get_available_providers())"
```

That example assumes `.venv` is the clean environment you chose for GPU. Do not run both install variants into it. If CUDA fails, use the CPU environment and leave the app's CUDA checkbox unchecked. No automatic OOM fallback is implemented.

## Manual workflow before models

```powershell
$env:MIDMINTON_PYTHON = (Resolve-Path .\.venv\Scripts\python.exe).Path
npm run desktop
```

Select a short recording, prepare it, add points manually, seek and export. The Python export extra (Pillow) is required even for project opening because preview score PNGs are generated by Python. The icon helper must run before Rust compilation. The first run may compile a substantial Rust dependency tree; that time is not inference time.

## Model preparation

Store local weights, upstream checkouts and manifests under `models/local/` or another local directory. This location is ignored by Git. Example manifests under `models/` are templates and deliberately fail checksum validation until real models are registered. The app never downloads weights.

### YOLOX person model

Use [official YOLOX releases](https://github.com/Megvii-BaseDetection/YOLOX/releases) or its [model zoo](https://github.com/Megvii-BaseDetection/YOLOX#benchmark). Prefer a fixed-batch-one YOLOX-tiny 416x416 COCO ONNX export for the first low-memory trial. If an official ONNX file already matches that contract, registration is enough; otherwise use a **separate conversion environment** with upstream dependencies and official weights.

[Official export options](https://github.com/Megvii-BaseDetection/YOLOX/blob/main/tools/export_onnx.py) include `--decode_in_inference`. For example, inside a trusted upstream checkout with its export environment installed:

```powershell
# Example executed from the upstream YOLOX checkout, not this project's root:
python tools/export_onnx.py -n yolox-tiny -c PATH_TO_OFFICIAL_WEIGHTS --output-name PATH_TO_YOLOX_TINY.onnx --no-onnxsim
```

Resolve those placeholders to actual paths. Upstream dependency compatibility may need pinning; record its commit and versions rather than altering the app environment. Do not use untrusted pickle checkpoints. Default upstream export leaves boxes undecoded; if you deliberately add `--decode_in_inference`, also pass `--decoded-boxes` below. From this project's root, using the app's environment:

```powershell
.\.venv\Scripts\python.exe .\tools\register_yolox.py .\models\local\yolox_tiny.onnx --size 416
```

This checks metadata and writes the SHA-256 manifest, but does not prove detection accuracy. Confirm box positions on a known frame. A YOLOv8/11/other ONNX file is not compatible with this adapter.

### TrackNet shuttle model

Obtain a trusted [TrackNetV3 checkout](https://github.com/qaz812345/TrackNetV3) and the checkpoint linked by its [official inference instructions](https://github.com/qaz812345/TrackNetV3#inference). Keep its MIT notice with the weights. Choose the TrackNet checkpoint, not InpaintNet. Use a separate conversion environment containing PyTorch and ONNX; obtain platform-specific PyTorch installation instructions from [pytorch.org](https://pytorch.org/get-started/locally/).

```powershell
# Example conversion environment, on target PC only:
py -3.11 -m venv .venv-convert
.\.venv-convert\Scripts\python.exe -m pip install torch onnx
.\.venv-convert\Scripts\python.exe .\tools\export_tracknet.py --source .\models\local\TrackNetV3 --checkpoint .\models\local\TrackNet_best.pt --output .\models\local\tracknet.onnx --fps 30
```

The converter reads `param_dict.seq_len`, `param_dict.bg_mode` and `model` from the checkpoint. It only supports RGB / median-concat contracts and uses safer tensor-only loading; do not bypass a rejected checkpoint with unsafe deserialization. It creates a manifest containing SHA-256 and the declared cadence. Check the training/validation cadence for your weights; the default 30 fps is a starting contract requiring footage validation, not a claim that all weights support all cadences.

Before use, compare ONNX and PyTorch heatmaps on the same input tensor and inspect a known rally. Export success alone is not parity validation. Current inference uses nonoverlapping temporal sequences and no InpaintNet, so upstream ensemble/rectification accuracy does not carry over. If the model misses your far-court shuttle, annotate representative frames and plan fine-tuning rather than hiding the misses with invented points.

In the app: select both real `.json` manifests, save, prepare the proxy **after selecting the shuttle manifest**, mark the court, suggest/draw and confirm the roster/type, save again, then analyse. Changing cadence requires preparing again. Keep experimental auto-awards off for the first benchmark. Review contacts, pending points and spectator windows before exporting.

## Build and reproducibility

Run `run_checks.ps1` first, then `npm run desktop:build` for NSIS. Development dependencies are downloaded here for the first time; commit the resulting npm/Cargo lockfiles, icons and a version record after review. Record `pip freeze` to a reviewed text file on the testing PC; remove any private package URLs/credentials before sharing it. The first source commit has no fabricated resolved lockfiles.

The installer bundles the authored Python package **source**, not a Python interpreter, FFmpeg, weights or CUDA DLLs. Confirm the installed build finds the external `MIDMINTON_PYTHON` interpreter and resources correctly. A completely self-contained offline installer remains future packaging work.
