#!/usr/bin/env node
// Polygon-only preview; PATH strokes and text glyphs are deliberately excluded.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const usage = 'Usage: node scripts/render-svg.mjs INPUT.gds TOP OUTPUT.svg [--window LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y [MAX_WORK]]';
const escape = text => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

function readWindow(args) {
  if (args[0] !== '--window' || ![7, 8].includes(args.length)) throw Error(usage);
  const [minX, minY, maxX, maxY] = args.slice(3, 7).map(Number);
  const width = maxX - minX;
  const height = maxY - minY;
  if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
    throw Error('SVG window must have finite positive width and height');
  }
  return { minX, minY, maxY, width, height };
}

function runGds(args) {
  const child = spawnSync(process.execPath, [path.join(root, 'scripts/gds.mjs'), ...args], {
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
    timeout: 30000,
  });
  if (child.error) throw child.error;
  if (child.status !== 0) {
    const diagnostic = (child.stderr || child.stdout).trim();
    let message;
    try { message = JSON.parse(diagnostic)?.error; } catch {}
    throw Error(message || diagnostic || 'GDSII command failed');
  }
  return JSON.parse(child.stdout);
}

try {
  const [input, top, output, ...options] = process.argv.slice(2);
  if (!input || !top || !output) throw Error(usage);
  const window = options.length ? readWindow(options) : null;
  if (fs.existsSync(output)) throw Error('Output already exists');
  const result = window
    ? runGds(['query', input, top, ...options.slice(1), '--geometry'])
    : runGds(['flatten', input, top, '100000']);
  const polygons = window ? result.polygons : result.layout.polygons;

  let viewBox;
  let strokeWidth;
  let clip = '';
  if (window) {
    const { minX, minY, maxY, width, height } = window;
    viewBox = [minX, -maxY, width, height];
    strokeWidth = Math.max(width, height) / 750;
    clip = `<clipPath id="window"><rect x="${minX}" y="${minY}" width="${width}" height="${height}"/></clipPath>`;
  } else {
    const bounds = result.polygon_bounds;
    if (!bounds) throw Error('No polygon geometry to preview');
    const width = Math.max(1, bounds.max_x - bounds.min_x);
    const height = Math.max(1, bounds.max_y - bounds.min_y);
    const pad = Math.max(width, height) * 0.04;
    viewBox = [bounds.min_x - pad, -bounds.max_y - pad, width + 2 * pad, height + 2 * pad];
    strokeWidth = pad / 30;
  }
  const shapes = polygons.map(polygon => {
    const points = polygon.points.map(point => `${point.x},${point.y}`).join(' ');
    const hue = (polygon.layer * 137) % 360;
    const title = `${polygon.instance_path} (${polygon.source_cell}) layer ${polygon.layer}/${polygon.datatype}`;
    return `<polygon points="${points}" fill="hsl(${hue} 70% 55%)" fill-opacity="0.65" fill-rule="evenodd" stroke="currentColor" stroke-width="${strokeWidth}"><title>${escape(title)}</title></polygon>`;
  }).join('\n');
  const clipAttribute = window ? ' clip-path="url(#window)"' : '';
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="700" viewBox="${viewBox.join(' ')}" style="background:#111827;color:#d1d5db"><title>GDSII polygon-only preview</title><desc>PATH strokes and text glyphs excluded. Coordinates in database units.</desc>${clip}<g transform="scale(1,-1)"${clipAttribute}>${shapes}</g></svg>\n`;
  fs.writeFileSync(output, svg, { flag: 'wx' });
  console.log(JSON.stringify({ output: path.resolve(output), polygons: polygons.length }));
} catch (error) {
  console.error(JSON.stringify({ error: error.message }));
  process.exitCode = 1;
}
