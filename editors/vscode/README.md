# Zython for VS Code

Errors as you save, hover with the types Zython infers, go to definition,
completion and debugging (breakpoints, stepping, the call stack) for Python
files, through `zy lsp` and `zy dap`.

## Install from this folder

```
npm install
npx @vscode/vsce package
code --install-extension zython-0.1.0.vsix
```

`zy` must be on the `PATH`, or set `zython.path` in the settings.

## Debugging

Run and Debug → "Zython: current file", or a `launch.json` entry:

```json
{ "type": "zython", "request": "launch", "name": "Zython", "program": "${file}" }
```
