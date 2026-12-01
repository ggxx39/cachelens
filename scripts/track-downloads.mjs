#!/usr/bin/env node

/**
 * CacheLens Release Download Tracker
 * Fetches download statistics from ggxx39/cachelens-releases, maintains
 * download-history.csv, and generates docs/release/DOWNLOADS.md.
 */

import { execSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const DOCS_DIR = path.join(REPO_ROOT, 'docs', 'release');
const CSV_PATH = path.join(DOCS_DIR, 'download-history.csv');
const MD_PATH = path.join(DOCS_DIR, 'DOWNLOADS.md');

const RELEASES_REPOS = ['ggxx39/cachelens', 'ggxx39/cachelens-releases'];

async function fetchRepoReleases(repo) {
  try {
    const ghOutput = execSync(`gh api repos/${repo}/releases`, {
      encoding: 'utf8',
      stdio: ['pipe', 'pipe', 'ignore'],
    });
    return JSON.parse(ghOutput);
  } catch {
    const token = process.env.GH_TOKEN || process.env.GITHUB_TOKEN;
    const headers = {
      'User-Agent': 'CacheLens-Download-Tracker',
      Accept: 'application/vnd.github+json',
    };
    if (token) {
      headers.Authorization = `Bearer ${token}`;
    }
    const res = await fetch(`https://api.github.com/repos/${repo}/releases`, { headers });
    if (!res.ok) {
      return [];
    }
    return await res.json();
  }
}

async function fetchReleases() {
  const byTag = new Map();
  for (const repo of RELEASES_REPOS) {
    const list = await fetchRepoReleases(repo);
    if (!Array.isArray(list)) continue;
    for (const rel of list) {
      const tag = rel.tag_name;
      if (!byTag.has(tag)) {
        byTag.set(tag, {
          ...rel,
          assets: (rel.assets || []).map((a) => ({ ...a })),
        });
      } else {
        const existing = byTag.get(tag);
        for (const asset of rel.assets || []) {
          const match = existing.assets.find((a) => a.name === asset.name);
          if (match) {
            match.download_count = (match.download_count || 0) + (asset.download_count || 0);
          } else {
            existing.assets.push({ ...asset });
          }
        }
      }
    }
  }
  return Array.from(byTag.values());
}

function parseCSV(content) {
  const lines = content.trim().split('\n');
  if (lines.length <= 1) return [];
  const rows = [];
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    const [date, tag, asset, downloads, delta] = line.split(',');
    rows.push({
      date,
      tag,
      asset,
      downloads: parseInt(downloads, 10) || 0,
      delta: parseInt(delta, 10) || 0,
    });
  }
  return rows;
}

function serializeCSV(rows) {
  const header = 'date,tag,asset,downloads,delta\n';
  const body = rows
    .map((r) => `${r.date},${r.tag},${r.asset},${r.downloads},${r.delta}`)
    .join('\n');
  return header + body + '\n';
}

async function main() {
  const releases = await fetchReleases();
  if (!Array.isArray(releases) || releases.length === 0) {
    console.error('No releases found.');
    process.exit(1);
  }

  // Sort releases by published date descending
  releases.sort((a, b) => new Date(b.published_at) - new Date(a.published_at));

  const now = new Date();
  const today = now.toISOString().slice(0, 10);
  const nowStr = now.toISOString().replace('T', ' ').slice(0, 19) + ' UTC';

  const isFirstRun = !fs.existsSync(CSV_PATH);
  let history = [];
  if (!isFirstRun) {
    history = parseCSV(fs.readFileSync(CSV_PATH, 'utf8'));
  }

  let totalDmgDownloads = 0;
  let todayDmgDelta = 0;
  const releaseStats = [];

  for (const rel of releases) {
    const tag = rel.tag_name;
    const publishedAt = rel.published_at ? rel.published_at.slice(0, 10) : '-';
    let dmgDownloads = 0;
    let shaDownloads = 0;

    for (const asset of rel.assets || []) {
      const assetName = asset.name;
      const downloads = asset.download_count || 0;

      if (assetName.endsWith('.dmg')) {
        dmgDownloads += downloads;
        totalDmgDownloads += downloads;
      } else if (assetName.endsWith('.sha256')) {
        shaDownloads += downloads;
      }

      // Track in history
      const existingEntries = history.filter(
        (h) => h.tag === tag && h.asset === assetName
      );
      const todayIndex = history.findIndex(
        (h) => h.date === today && h.tag === tag && h.asset === assetName
      );

      // Previous record before today
      const pastEntries = existingEntries.filter((h) => h.date < today);
      const lastPastRecord = pastEntries.length > 0 ? pastEntries[pastEntries.length - 1] : null;

      let delta = 0;
      if (lastPastRecord) {
        delta = Math.max(0, downloads - lastPastRecord.downloads);
      } else if (isFirstRun) {
        // First baseline establishment
        delta = 0;
      } else if (existingEntries.length === 0) {
        // A newly published release
        delta = downloads;
      } else {
        delta = 0;
      }

      if (assetName.endsWith('.dmg')) {
        todayDmgDelta += delta;
      }

      const newEntry = { date: today, tag, asset: assetName, downloads, delta };
      if (todayIndex >= 0) {
        history[todayIndex] = newEntry;
      } else {
        history.push(newEntry);
      }
    }

    releaseStats.push({
      tag,
      name: rel.name || tag,
      publishedAt,
      dmgDownloads,
      shaDownloads,
      total: dmgDownloads + shaDownloads,
      url: rel.html_url,
    });
  }

  // Sort history: date asc, tag desc, asset asc
  history.sort((a, b) => {
    if (a.date !== b.date) return a.date.localeCompare(b.date);
    if (a.tag !== b.tag) return b.tag.localeCompare(a.tag);
    return a.asset.localeCompare(b.asset);
  });

  // Write CSV
  if (!fs.existsSync(DOCS_DIR)) {
    fs.mkdirSync(DOCS_DIR, { recursive: true });
  }
  fs.writeFileSync(CSV_PATH, serializeCSV(history), 'utf8');

  // Build Markdown report
  const latestRel = releaseStats[0] || { tag: '-', dmgDownloads: 0 };
  const mdContent = [
    '# CacheLens Download Statistics',
    '',
    '*Auto-generated by `scripts/track-downloads.sh`. Updated daily via GitHub Actions.*',
    '',
    '## Overview',
    '',
    '| Metric | Value |',
    '| :--- | :--- |',
    `| **Total DMG Downloads** | **${totalDmgDownloads}** |`,
    `| **Latest Release (${latestRel.tag})** | **${latestRel.dmgDownloads}** |`,
    `| **Today's New DMG Downloads** | **+${todayDmgDelta}** |`,
    `| **Last Updated** | ${nowStr} |`,
    '',
    '## Releases Breakdown',
    '',
    '| Version | Released | CacheLens.dmg | Checksum (.sha256) | Total |',
    '| :--- | :--- | :---: | :---: | :---: |',
    ...releaseStats.map(
      (r) =>
        `| [${r.tag}](${r.url}) | ${r.publishedAt} | **${r.dmgDownloads}** | ${r.shaDownloads} | ${r.total} |`
    ),
    '',
    '## Daily History (CacheLens.dmg)',
    '',
    '| Date | Version | Total Downloads | Daily Delta |',
    '| :--- | :--- | :---: | :---: |',
    ...history
      .filter((h) => h.asset === 'CacheLens.dmg')
      .slice(-30) // Show last 30 entries
      .reverse()
      .map(
        (h) =>
          `| ${h.date} | ${h.tag} | ${h.downloads} | ${h.delta > 0 ? `+${h.delta}` : '0'} |`
      ),
    '',
  ].join('\n');

  fs.writeFileSync(MD_PATH, mdContent, 'utf8');

  // Console output
  console.log(`\n======================================================`);
  console.log(`  CacheLens Download Statistics (${today})`);
  console.log(`======================================================`);
  console.log(`  Total DMG Downloads:       ${totalDmgDownloads}`);
  console.log(`  Latest Release (${latestRel.tag}):  ${latestRel.dmgDownloads}`);
  console.log(`  Today's New DMG Downloads: +${todayDmgDelta}`);
  console.log(`------------------------------------------------------`);
  console.log(`  Version   Released     DMG   SHA256  Total`);
  for (const r of releaseStats) {
    console.log(
      `  ${r.tag.padEnd(9)} ${r.publishedAt}   ${String(r.dmgDownloads).padStart(3)}   ${String(r.shaDownloads).padStart(6)}  ${String(r.total).padStart(5)}`
    );
  }
  console.log(`======================================================`);
  console.log(`Updated files:`);
  console.log(`  - ${path.relative(REPO_ROOT, CSV_PATH)}`);
  console.log(`  - ${path.relative(REPO_ROOT, MD_PATH)}\n`);
}

main().catch((err) => {
  console.error('Failed to track downloads:', err);
  process.exit(1);
});
