#!/usr/bin/env node

/**
 * CacheLens Real-time Download Analytics Viewer
 * Queries download events from Cloudflare D1 (cachelens-analytics) and prints formatted tables.
 */

import { execSync } from 'node:child_process';

const DB_NAME = 'cachelens-analytics';

function queryD1(sql) {
  try {
    const raw = execSync(
      `wrangler d1 execute "${DB_NAME}" --remote --json --command "${sql.replace(/"/g, '\\"')}"`,
      { encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'] }
    );
    const parsed = JSON.parse(raw);
    return parsed[0]?.results || [];
  } catch (err) {
    console.error('D1 query error:', err.message);
    return [];
  }
}

async function main() {
  console.log('\n================================================================================');
  console.log('                  CacheLens Real-time Download Analytics (D1)                  ');
  console.log('================================================================================');

  const totalRows = queryD1('SELECT count(*) as total, count(DISTINCT ip) as unique_ips FROM download_events');
  const total = totalRows[0]?.total || 0;
  const uniqueIps = totalRows[0]?.unique_ips || 0;
  console.log(`\n  📊 Total Logged Downloads: ${total} | Unique IPs: ${uniqueIps}`);

  console.log('\n--- 📌 Recent 20 Download Events ---');
  const recent = queryD1(`
    SELECT
      id,
      substr(timestamp, 1, 19) as time_utc,
      ip,
      coalesce(country, '-') as country,
      coalesce(city, '-') as city,
      substr(coalesce(user_agent, '-'), 1, 35) as user_agent
    FROM download_events
    ORDER BY id DESC
    LIMIT 20
  `);

  if (recent.length === 0) {
    console.log('  (No download events recorded yet)');
  } else {
    console.table(recent);
  }

  console.log('\n--- 🌍 Downloads by Country ---');
  const countries = queryD1(`
    SELECT
      coalesce(country, 'Unknown') as country,
      count(*) as downloads,
      count(DISTINCT ip) as unique_ips
    FROM download_events
    GROUP BY country
    ORDER BY downloads DESC
    LIMIT 10
  `);

  if (countries.length > 0) {
    console.table(countries);
  } else {
    console.log('  (No data)');
  }

  console.log('\n--- 📅 Downloads by Date ---');
  const dates = queryD1(`
    SELECT
      substr(timestamp, 1, 10) as date,
      count(*) as downloads,
      count(DISTINCT ip) as unique_ips
    FROM download_events
    GROUP BY date
    ORDER BY date DESC
    LIMIT 14
  `);

  if (dates.length > 0) {
    console.table(dates);
  } else {
    console.log('  (No data)');
  }

  console.log('\n================================================================================\n');
}

main();
