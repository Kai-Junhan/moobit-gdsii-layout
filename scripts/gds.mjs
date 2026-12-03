#!/usr/bin/env node
// File transport only. All binary semantics and geometry run in MoonBit.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const args = process.argv.slice(2);
const geometry = ['query', 'query-batch', 'query-layers'].includes(args[0]) && args.at(-1) === '--geometry';
if (geometry) args.pop();
const usage = 'Usage: node scripts/gds.mjs inspect INPUT | inventory INPUT TOP [MAX_WORK] | flatten INPUT TOP [MAX_WORK] | query INPUT TOP LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y [MAX_WORK] [--geometry] | query-batch INPUT TOP LAYER DATATYPE WINDOWS.json [MAX_WORK] [--geometry] | query-layers INPUT TOP LAYERS.json WINDOWS.json [MAX_WORK] [--geometry] | extract INPUT TOP LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y OUTPUT [MAX_WORK] | roundtrip INPUT OUTPUT | create MODEL.json OUTPUT';

function readInput(file) {
  const info = fs.statSync(file);
  if (!info.isFile() || info.size > 16777216) throw Error('Input must be a regular file of at most 16 MiB');
  return fs.readFileSync(file);
}

function readJson(file) {
  return JSON.parse(readInput(file).toString('utf8').replace(/^\uFEFF/, ''));
}
try {
  if (args[0] === '--help') { console.log(usage); }
  else {
    const [operation, source, destination, limit] = args;
    const counts = { inspect: 2, inventory: 3, flatten: 3, query: 9, 'query-batch': 6, 'query-layers': 5, extract: 10, roundtrip: 3, create: 3 };
    const batch = operation === 'query-batch';
    const windowOperation = operation === 'query' || batch || operation === 'extract';
    const multiLayer = operation === 'query-layers';
    const acceptsBudget = operation === 'flatten' || operation === 'inventory' || windowOperation || multiLayer;
    if (!Object.hasOwn(counts, operation) || args.length < counts[operation] || args.length > counts[operation] + Number(acceptsBudget)) throw Error(usage);
    const request = { operation };
    if (operation === 'create') request.library = readJson(source);
    const binary = operation === 'create' ? {} : { input: readInput(source) };
    if (acceptsBudget) {
      request.top = destination;
      let work = limit;
      if (multiLayer) {
        request.geometry = geometry;
        request.layers = readJson(args[3]);
        request.windows = readJson(args[4]);
        work = args[5];
      } else if (windowOperation) {
        request.geometry = geometry;
        const fields = batch ? ['layer', 'datatype'] : ['layer', 'datatype', 'min_x', 'min_y', 'max_x', 'max_y'];
        for (const [i, field] of fields.entries()) {
          const value = args[i + 3];
          if (!value.trim() || !Number.isFinite(Number(value))) throw Error(`${field} must be finite`);
          request[field] = Number(value);
        }
        if (batch) request.windows = readJson(args[5]);
        work = args[counts[operation]];
      }
      if (work !== undefined) {
        request.max_work = Number(work);
        if (!Number.isSafeInteger(request.max_work) || request.max_work < 1 || request.max_work > 2147483647) throw Error('MAX_WORK must be a positive Int32');
      }
    }
    globalThis.__gds_input = JSON.stringify(request);
    globalThis.__gds_binary = binary;
    const compiled = path.join(root, '_build/js/release/build/cmd/gds/gds.js');
    if (!fs.existsSync(compiled)) throw Error('Run moon build --target js --release first');
    if (operation === 'create' || operation === 'roundtrip' || operation === 'extract') {
      const output = operation === 'extract' ? args[9] : destination;
      if (fs.existsSync(output)) throw Error('Output already exists; choose a new path');
      const originalLog = console.log;
      let result;
      console.log = line => { result = JSON.parse(line); };
      try { await import(pathToFileURL(compiled)); } finally { console.log = originalLog; }
      if (result?.error) throw Error(result.error);
      if (!(binary.output instanceof Uint8Array) || result?.bytes !== binary.output.byteLength) throw Error('Missing MoonBit byte output');
      fs.writeFileSync(output, binary.output, { flag: 'wx' });
      console.log(JSON.stringify({ output: path.resolve(output), bytes: binary.output.byteLength }));
    } else await import(pathToFileURL(compiled));
  }
} catch (error) {
  console.error(JSON.stringify({ error: error.message }));
  process.exitCode = 1;
}
