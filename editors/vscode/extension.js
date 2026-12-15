// Zython for VS Code: the language server (`zy lsp`) and the debugger
// (`zy dap`), both over standard input/output.
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

function zyPath() {
  return vscode.workspace.getConfiguration("zython").get("path") || "zy";
}

function activate(context) {
  client = new LanguageClient(
    "zython",
    "Zython",
    { command: zyPath(), args: ["lsp"] },
    { documentSelector: [{ scheme: "file", language: "python" }] }
  );
  client.start();
  context.subscriptions.push(
    vscode.debug.registerDebugAdapterDescriptorFactory("zython", {
      createDebugAdapterDescriptor() {
        return new vscode.DebugAdapterExecutable(zyPath(), ["dap"]);
      },
    })
  );
}

function deactivate() {
  return client ? client.stop() : undefined;
}

module.exports = { activate, deactivate };
