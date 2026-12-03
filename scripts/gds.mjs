#!/usr/bin/env node
// File transport only. All binary semantics and geometry run in MoonBit.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const args = process.argv.slice(2);
const geometry = args[0] === 'query' && args.at(-1) === '--geometry';
if (geometry) args.pop();
const usage = 'Usage: node scripts/gds.mjs inspect INPUT | flatten INPUT TOP [MAX_WORK] | query INPUT TOP LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y [MAX_WORK] [--geometry] | roundtrip INPUT OUTPUT | create MODEL.json OUTPUT';
try {
  if (args[0] === '--help') { console.log(usage); }
  else {
    const [operation, source, destination, limit] = args;
    const counts = { inspect: 2, flatten: 3, query: 9, roundtrip: 3, create: 3 };
    if (!Object.hasOwn(counts, operation) || args.length < counts[operation] || args.length > counts[operation] + (['flatten', 'query'].includes(operation) ? 1 : 0)) throw Error(usage);
    if (!fs.statSync(source).isFile() || fs.statSync(source).size > 16777216) throw Error('Input must be a regular file of at most 16 MiB');
    const request = { operation };
    if (operation === 'create') request.library = JSON.parse(fs.readFileSync(source, 'utf8').replace(/^\uFEFF/, ''));
    const binary = operation === 'create' ? {} : { input: fs.readFileSync(source) };
    if (operation === 'flatten' || operation === 'query') {
      request.top = destination;
      let work = limit;
      if (operation === 'query') {
        request.geometry = geometry;
        const fields = ['layer', 'datatype', 'min_x', 'min_y', 'max_x', 'max_y'];
        for (const [i, field] of fields.entries()) {
          const value = args[i + 3];
          if (!value.trim() || !Number.isFinite(Number(value))) throw Error(`${field} must be finite`);
          request[field] = Number(value);
        }
        work = args[9];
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
    if (operation === 'create' || operation === 'roundtrip') {
      if (fs.existsSync(destination)) throw Error('Output already exists; choose a new path');
      const originalLog = console.log;
      let result;
      console.log = line => { result = JSON.parse(line); };
      try { await import(pathToFileURL(compiled)); } finally { console.log = originalLog; }
      if (result?.error) throw Error(result.error);
      if (!(binary.output instanceof Uint8Array) || result?.bytes !== binary.output.byteLength) throw Error('Missing MoonBit byte output');
      fs.writeFileSync(destination, binary.output, { flag: 'wx' });
      console.log(JSON.stringify({ output: path.resolve(destination), bytes: binary.output.byteLength }));
    } else await import(pathToFileURL(compiled));
  }
} catch (error) {
  console.error(JSON.stringify({ error: error.message }));
  process.exitCode = 1;
}
