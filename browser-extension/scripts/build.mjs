import { build } from "esbuild";
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";
import process from "node:process";

const root = process.cwd();
const outdir = path.join(root, "dist");

await rm(outdir, { recursive: true, force: true });
await mkdir(outdir, { recursive: true });

const common = {
  bundle: true,
  sourcemap: true,
  target: "chrome123",
  logLevel: "info",
  define: {
    "process.env.NODE_ENV": JSON.stringify("production"),
  },
};

await Promise.all([
  build({
    ...common,
    entryPoints: [path.join(root, "src/background/service-worker.ts")],
    outfile: path.join(outdir, "service-worker.js"),
    format: "esm",
  }),
  build({
    ...common,
    entryPoints: [path.join(root, "src/content/content-script.ts")],
    outfile: path.join(outdir, "content.js"),
    format: "iife",
  }),
  build({
    ...common,
    entryPoints: [path.join(root, "src/popup/popup.ts")],
    outfile: path.join(outdir, "popup.js"),
    format: "esm",
  }),
  build({
    ...common,
    entryPoints: [path.join(root, "src/options/options.ts")],
    outfile: path.join(outdir, "options.js"),
    format: "esm",
  }),
  build({
    ...common,
    entryPoints: [path.join(root, "src/unlock/unlock.ts")],
    outfile: path.join(outdir, "unlock.js"),
    format: "esm",
  }),
]);

await cp(path.join(root, "public"), outdir, { recursive: true });
await cp(path.join(root, "src/styles"), path.join(outdir, "styles"), {
  recursive: true,
});

if (!existsSync(path.join(outdir, "manifest.json"))) {
  throw new Error("Build did not produce manifest.json");
}

// package.json is the single version source for the extension; stamp it
// into the built manifest so the shipped version cannot drift from it.
const packageJson = JSON.parse(
  await readFile(path.join(root, "package.json"), "utf8"),
);
if (typeof packageJson.version !== "string" || !packageJson.version) {
  throw new Error("package.json does not declare a version");
}
const manifestPath = path.join(outdir, "manifest.json");
const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
manifest.version = packageJson.version;
await writeFile(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
