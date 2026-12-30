// Takes the screenshots shown on a pull request's preview comment, and fails if
// a page has script errors, missing files or dead links to the site's own pages.
//
//   node script/preview_screenshots.js <site-url> <output-dir>
//
// <site-url> is a running copy of the built site, e.g. http://localhost:4000.

const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");

const [site, out] = process.argv.slice(2);
if (!site || !out) {
  console.error("usage: preview_screenshots.js <site-url> <output-dir>");
  process.exit(1);
}

const desktop = { width: 1280, height: 900 };
const phone = { width: 390, height: 844 };
const shots = [
  { name: "home", path: "/", viewport: desktop },
  { name: "home-phone", path: "/", viewport: phone },
  { name: "stats", path: "/stats.html", viewport: desktop, height: 2400 },
  { name: "stats-phone", path: "/stats.html", viewport: phone },
  { name: "post", path: null, viewport: desktop }, // newest post, found below
];

(async () => {
  fs.mkdirSync(out, { recursive: true });
  const browser = await chromium.launch();
  const failures = [];
  const checked = new Set();

  for (const shot of shots) {
    const page = await browser.newPage({ viewport: shot.viewport });
    // The built pages load analytics; a preview should not count as a visit.
    await page.route(/googletagmanager|google-analytics/, (route) => route.abort());
    page.on("pageerror", (error) => failures.push(`${shot.name}: ${error.message}`));
    page.on("response", (response) => {
      const sameSite = response.url().startsWith(site);
      if (sameSite && response.status() >= 400) {
        failures.push(`${shot.name}: ${response.status()} ${response.url()}`);
      }
    });

    let target = shot.path;
    if (target === null) {
      await page.goto(site + "/", { waitUntil: "load" });
      target = await page.getAttribute('a[href^="/20"]', "href");
    }
    await page.goto(site + target, { waitUntil: "load" });
    await page.evaluate(() => document.fonts.ready);

    // Every link to another page of this site has to lead somewhere.
    const links = await page.$$eval("a[href]", (anchors) => anchors.map((a) => a.href.split("#")[0]));
    for (const link of new Set(links.filter((l) => l.startsWith(site)))) {
      if (checked.has(link)) continue;
      checked.add(link);
      let response = await page.request.get(link);
      // GitHub Pages serves /name from name.html; the local server does not.
      if (response.status() === 404) response = await page.request.get(link + ".html");
      if (response.status() >= 400) failures.push(`${shot.name}: dead link ${link} (${response.status()})`);
    }

    const file = path.join(out, shot.name + ".png");
    if (shot.height) {
      await page.screenshot({ path: file, fullPage: true, clip: { x: 0, y: 0, width: shot.viewport.width, height: shot.height } });
    } else {
      await page.screenshot({ path: file });
    }
    console.log(`${shot.name}: ${target}`);
    await page.close();
  }

  await browser.close();
  if (failures.length) {
    console.error("Problems while loading pages:\n  " + [...new Set(failures)].join("\n  "));
    process.exit(1);
  }
})();
