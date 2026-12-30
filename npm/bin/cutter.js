#!/usr/bin/env node
"use strict";

const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const ext = process.platform === "win32" ? ".exe" : "";
const platform = `${process.platform}-${process.arch}`;
const binary = path.join(__dirname, `cutter-${platform}${ext}`);

if (!fs.existsSync(binary)) {
  const supported = fs
    .readdirSync(__dirname)
    .filter((name) => name.startsWith("cutter-"))
    .map((name) => name.replace("cutter-", "").replace(/\.exe$/, ""));
  console.error(
    `cutter: no binary for ${platform} in this package.` +
      (supported.length ? ` Supported: ${supported.join(", ")}` : "")
  );
  process.exit(1);
}

const result = spawnSync(binary, process.argv.slice(2), { stdio: "inherit" });
if (result.error) {
  console.error(`cutter: ${result.error.message}`);
  process.exit(1);
}
process.exit(result.status ?? 1);
