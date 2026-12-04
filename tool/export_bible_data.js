#!/usr/bin/env node
/**
 * Exports all memorization books from Romans-8/verses.js into
 * Romans8-App/assets/data/bible_memorize.json for 100% offline native use.
 */
const fs = require("fs");
const vm = require("vm");
const path = require("path");

const WEB_ROOT = path.resolve("f:/workspace/Romans-8");
const APP_ROOT = path.resolve("f:/workspace/Romans8-App");

const ctx = { window: {} };
const versesSrc = fs.readFileSync(path.join(WEB_ROOT, "verses.js"), "utf8");
vm.runInNewContext(versesSrc + "\n;this.__LIB = (typeof BIBLE_LIBRARY !== 'undefined') ? BIBLE_LIBRARY : window.BIBLE_LIBRARY;", ctx);

const lib = ctx.__LIB || {};
const books = [];

for (const [key, b] of Object.entries(lib)) {
  if (!b || !b.verses || b.isVirtualBookmarks) continue;
  const verses = {};
  for (const [vk, vt] of Object.entries(b.verses)) {
    if (typeof vt === "string" && vt.trim()) verses[String(vk)] = vt.trim();
  }
  const nums = Object.keys(verses).map(Number).filter(Number.isFinite).sort((a, b) => a - b);
  if (nums.length === 0) continue;
  books.push({
    key,
    name: b.name || key,
    category: b.category || "training",
    itemUnit: b.itemUnit || (b.verseLabels ? "과" : "절"),
    startVerse: nums[0],
    endVerse: nums[nums.length - 1],
    verseLabels: b.verseLabels || null,
    verses,
  });
}

const outDir = path.join(APP_ROOT, "assets/data");
fs.mkdirSync(outDir, { recursive: true });
const outPath = path.join(outDir, "bible_memorize.json");
fs.writeFileSync(outPath, JSON.stringify({ version: 1, books }, null, 2), "utf8");
console.log(`[export] Wrote ${outPath} — ${books.length} books:`, books.map((b) => `${b.name}(${Object.keys(b.verses).length})`).join(", "));
