# Contributing

Use an Apple silicon Mac running macOS 15 or later, Xcode and XcodeGen. The first build resolves Sparkle through Swift Package Manager. The project file is generated from `project.yml`.

```sh
./script/build_and_run.sh --build
./script/build_and_run.sh --test
python3 site/build.py
node --test site/tests/*.test.cjs
```

Running the script without arguments opens the isolated Debug preview. It does not terminate the installed release or require release signing credentials. Avoid testing local builds against your real input database.

## Privacy requirements

Keep keyboard input on the IOHIDManager run loop and aggregate events before persistence. Store individual key and modifier counts by day and only store quantized daily mouse grid cells. Never collect input text, event sequences or raw pointer coordinates. Only Sparkle may access the network to check for and download app updates.

## Pull requests

Describe the visible change, the checks you ran and any limitations. Use synthetic examples. Provide original sources and redistribution terms for any new asset. Keep release credentials, personal settings, traces and raw databases out of pull requests. See [SECURITY.md](SECURITY.md) for private reports.
