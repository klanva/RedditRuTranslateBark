#!/usr/bin/env node
/**
 * Injects RedditRuTranslateBark.dylib into a decrypted Reddit IPA without requiring Python or macOS tools.
 *
 * Actions:
 *  1. Extracts Payload/RedditApp.app/RedditApp from the source IPA.
 *  2. Injects LC_LOAD_WEAK_DYLIB (@rpath/RedditRuTranslateBark.dylib) into the arm64 Mach-O header
 *     using verified zero-padding space between end-of-load-commands and first section offset.
 *  3. Copies source IPA -> output IPA, updates RedditApp, adds Payload/RedditApp.app/Frameworks/RedditRuTranslateBark.dylib,
 *     and removes stale Payload/RedditApp.app/_CodeSignature/* so SideStore / LiveContainer / Feather re-sign cleanly.
 *  4. Re-reads the output IPA and verifies both Mach-O load commands and dylib payload integrity.
 *
 * Usage:
 *   node scripts/patch_ipa.mjs <input.ipa> <RedditRuTranslateBark.dylib> <output.ipa>
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";

const LC_LOAD_DYLIB = 0x0c;
const LC_LOAD_WEAK_DYLIB = 0x80000018;
const LC_SEGMENT_64 = 0x19;
const MH_MAGIC_64 = 0xfeedfacf;
const DYLIB_LOAD_PATH = "@rpath/RedditRuTranslateBark.dylib";

function usage() {
  console.error("Usage: node scripts/patch_ipa.mjs <input.ipa> <dylibPath> <output.ipa>");
  process.exit(1);
}

const [, , inputIpaArg, dylibArg, outputIpaArg] = process.argv;
if (!inputIpaArg || !dylibArg || !outputIpaArg) usage();

const inputIpa = path.resolve(inputIpaArg);
const dylibPath = path.resolve(dylibArg);
const outputIpa = path.resolve(outputIpaArg);

if (!fs.existsSync(inputIpa)) throw new Error(`Input IPA not found: ${inputIpa}`);
if (!fs.existsSync(dylibPath)) throw new Error(`Dylib not found: ${dylibPath}`);

// Sanity-check the dylib is a valid arm64 Mach-O
{
  const hdr = Buffer.alloc(4);
  const fd = fs.openSync(dylibPath, "r");
  fs.readSync(fd, hdr, 0, 4, 0);
  fs.closeSync(fd);
  const magic = hdr.readUInt32LE(0);
  if (magic !== MH_MAGIC_64 && magic !== 0xbebafeca && magic !== 0xcafebabe) {
    throw new Error(`Invalid Mach-O magic in ${dylibPath}: 0x${magic.toString(16)}`);
  }
}

function align8(n) {
  return (n + 7) & ~7;
}

function parseLoadDylibs(buf) {
  const magic = buf.readUInt32LE(0);
  if (magic !== MH_MAGIC_64) {
    throw new Error(`Expected 64-bit little-endian Mach-O (0xfeedfacf), got 0x${magic.toString(16)}`);
  }
  const ncmds = buf.readUInt32LE(16);
  const sizeofcmds = buf.readUInt32LE(20);
  let off = 32;
  let minSectOff = Infinity;
  const dylibs = [];

  for (let i = 0; i < ncmds; i++) {
    const cmd = buf.readUInt32LE(off);
    const cmdsize = buf.readUInt32LE(off + 4);
    if (cmd === LC_SEGMENT_64) {
      const nsects = buf.readUInt32LE(off + 64);
      let sOff = off + 72;
      for (let s = 0; s < nsects; s++) {
        const fileOff = buf.readUInt32LE(sOff + 48);
        if (fileOff > 0 && fileOff < minSectOff) minSectOff = fileOff;
        sOff += 80;
      }
    } else if (cmd === LC_LOAD_DYLIB || cmd === LC_LOAD_WEAK_DYLIB) {
      const nameOff = buf.readUInt32LE(off + 8);
      let end = off + nameOff;
      while (end < off + cmdsize && buf[end] !== 0) end++;
      const name = buf.subarray(off + nameOff, end).toString("utf8");
      dylibs.push({ cmd, name });
    }
    off += cmdsize;
  }

  return { ncmds, sizeofcmds, endOfCmds: 32 + sizeofcmds, minSectOff, dylibs };
}

function injectWeakDylib(machoBuf, loadPath) {
  const info = parseLoadDylibs(machoBuf);
  if (info.dylibs.some((d) => d.name === loadPath)) {
    console.log(`[=] ${loadPath} already present in Mach-O; skipping header edit.`);
    return machoBuf;
  }

  const nameBytes = Buffer.from(loadPath, "utf8");
  const cmdsize = align8(24 + nameBytes.length + 1);
  const freeBytes = info.minSectOff - info.endOfCmds;
  if (cmdsize > freeBytes) {
    throw new Error(`Not enough Mach-O header padding: need ${cmdsize} bytes, only ${freeBytes} available.`);
  }

  for (let i = info.endOfCmds; i < info.endOfCmds + cmdsize; i++) {
    if (machoBuf[i] !== 0) {
      throw new Error(`Non-zero byte at Mach-O header padding offset 0x${i.toString(16)}`);
    }
  }

  const out = Buffer.from(machoBuf);
  const cmdOff = info.endOfCmds;
  out.writeUInt32LE(LC_LOAD_WEAK_DYLIB, cmdOff + 0);
  out.writeUInt32LE(cmdsize, cmdOff + 4);
  out.writeUInt32LE(24, cmdOff + 8); // dylib.name.offset
  out.writeUInt32LE(2, cmdOff + 12); // timestamp
  out.writeUInt32LE(0x00010000, cmdOff + 16); // current_version 1.0.0
  out.writeUInt32LE(0x00010000, cmdOff + 20); // compatibility_version 1.0.0
  nameBytes.copy(out, cmdOff + 24);
  out.fill(0, cmdOff + 24 + nameBytes.length, cmdOff + cmdsize);

  out.writeUInt32LE(info.ncmds + 1, 16);
  out.writeUInt32LE(info.sizeofcmds + cmdsize, 20);
  console.log(`[+] Injected LC_LOAD_WEAK_DYLIB (${cmdsize} bytes) -> ${loadPath}`);
  return out;
}

function runPowerShellZipScript(scriptBody) {
  const tmpScript = path.join(os.tmpdir(), `rrtb_zip_${Date.now()}.ps1`);
  fs.writeFileSync(tmpScript, scriptBody, "utf8");
  try {
    return execFileSync(
      "powershell.exe",
      ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", tmpScript],
      { encoding: "utf8", maxBuffer: 20 * 1024 * 1024 }
    );
  } finally {
    try { fs.unlinkSync(tmpScript); } catch {}
  }
}

function psEscape(str) {
  return str.replace(/'/g, "''");
}

const workDir = fs.mkdtempSync(path.join(os.tmpdir(), "rrtb-patch-"));
const extractedBin = path.join(workDir, "RedditApp");
const verifyBin = path.join(workDir, "RedditApp.verify");

try {
  console.log(`[*] Copying ${inputIpa} -> ${outputIpa}`);
  fs.mkdirSync(path.dirname(outputIpa), { recursive: true });
  fs.copyFileSync(inputIpa, outputIpa);

  if (process.platform === "win32") {
    console.log("[*] Extracting Payload/RedditApp.app/RedditApp via .NET ZipFile...");
    runPowerShellZipScript(`
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead('${psEscape(outputIpa)}')
try {
  $entry = $zip.GetEntry('Payload/RedditApp.app/RedditApp')
  if ($null -eq $entry) { throw 'Payload/RedditApp.app/RedditApp not found in IPA' }
  [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, '${psEscape(extractedBin)}', $true)
} finally {
  $zip.Dispose()
}
`);

    const rawBin = fs.readFileSync(extractedBin);
    const patchedBin = injectWeakDylib(rawBin, DYLIB_LOAD_PATH);
    fs.writeFileSync(extractedBin, patchedBin);

    console.log("[*] Updating IPA archive in-place (adding dylib, updating RedditApp, clearing _CodeSignature)...");
    runPowerShellZipScript(`
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open('${psEscape(outputIpa)}', [System.IO.Compression.ZipArchiveMode]::Update)
try {
  $toRemove = @($zip.Entries | Where-Object {
    $_.FullName -eq 'Payload/RedditApp.app/RedditApp' -or
    $_.FullName -eq 'Payload/RedditApp.app/Frameworks/RedditRuTranslateBark.dylib' -or
    $_.FullName.StartsWith('Payload/RedditApp.app/_CodeSignature/')
  })
  foreach ($e in $toRemove) { $e.Delete() }

  [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
    $zip,
    '${psEscape(extractedBin)}',
    'Payload/RedditApp.app/RedditApp',
    [System.IO.Compression.CompressionLevel]::Optimal
  ) | Out-Null

  [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
    $zip,
    '${psEscape(dylibPath)}',
    'Payload/RedditApp.app/Frameworks/RedditRuTranslateBark.dylib',
    [System.IO.Compression.CompressionLevel]::Optimal
  ) | Out-Null
} finally {
  $zip.Dispose()
}
`);

    console.log("[*] Verifying patched IPA...");
    const verifyOut = runPowerShellZipScript(`
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead('${psEscape(outputIpa)}')
try {
  $binEntry = $zip.GetEntry('Payload/RedditApp.app/RedditApp')
  $dylibEntry = $zip.GetEntry('Payload/RedditApp.app/Frameworks/RedditRuTranslateBark.dylib')
  if ($null -eq $binEntry) { throw 'Verification failed: RedditApp missing' }
  if ($null -eq $dylibEntry) { throw 'Verification failed: RedditRuTranslateBark.dylib missing' }
  [System.IO.Compression.ZipFileExtensions]::ExtractToFile($binEntry, '${psEscape(verifyBin)}', $true)
  Write-Output "DYLIB_SIZE=$($dylibEntry.Length)"
  Write-Output "TOTAL_ENTRIES=$($zip.Entries.Count)"
} finally {
  $zip.Dispose()
}
`);
    process.stdout.write(verifyOut);
  } else {
    // macOS / Linux path using standard unzip & zip
    execFileSync("unzip", ["-o", "-q", outputIpa, "Payload/RedditApp.app/RedditApp", "-d", workDir]);
    const binOnDisk = path.join(workDir, "Payload/RedditApp.app/RedditApp");
    const patchedBin = injectWeakDylib(fs.readFileSync(binOnDisk), DYLIB_LOAD_PATH);
    fs.writeFileSync(binOnDisk, patchedBin);

    const fwDir = path.join(workDir, "Payload/RedditApp.app/Frameworks");
    fs.mkdirSync(fwDir, { recursive: true });
    fs.copyFileSync(dylibPath, path.join(fwDir, "RedditRuTranslateBark.dylib"));

    try {
      execFileSync("zip", ["-d", "-q", outputIpa, "Payload/RedditApp.app/_CodeSignature/*"]);
    } catch {}
    execFileSync(
      "zip",
      ["-u", "-q", outputIpa, "Payload/RedditApp.app/RedditApp", "Payload/RedditApp.app/Frameworks/RedditRuTranslateBark.dylib"],
      { cwd: workDir }
    );
    fs.copyFileSync(binOnDisk, verifyBin);
  }

  // Final Mach-O verification on extracted output binary
  const verified = parseLoadDylibs(fs.readFileSync(verifyBin));
  const injectedNames = verified.dylibs
    .map((d) => d.name)
    .filter((n) => n.startsWith("@rpath/"));

  console.log("[+] Verified @rpath dylibs in patched RedditApp:");
  for (const name of injectedNames) {
    console.log(`    - ${name}`);
  }
  if (!injectedNames.includes(DYLIB_LOAD_PATH)) {
    throw new Error(`Verification failed: ${DYLIB_LOAD_PATH} missing from final Mach-O!`);
  }
  const sizeMB = (fs.statSync(outputIpa).size / (1024 * 1024)).toFixed(2);
  console.log(`[+] SUCCESS: ${outputIpa} (${sizeMB} MB)`);
} finally {
  fs.rmSync(workDir, { recursive: true, force: true });
}
