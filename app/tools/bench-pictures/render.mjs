// Renders pages to PNG with the browser tool's Chrome:
//
//   browser run render.mjs PAGES_DIR OUT_DIR JSON
//
// JSON is a list of { page, out, width, height, scale, transparent }: the
// page is shown at width x height CSS pixels with that device pixel ratio
// (2 for a Retina Mac), so the PNG is (width * scale) x (height * scale).
// transparent leaves the page background see-through (for the window with
// its shadow). make.py calls this; Chrome's PNGs are re-encoded there.
import fs from 'fs';
import path from 'path';
import { pathToFileURL } from 'url';

export default async ({ page, context, args, log }) => {
  const [pagesDir, outDir, json] = args.filter((a) => !a.startsWith('--'));
  const jobs = JSON.parse(json);
  const cdp = await context.newCDPSession(page);
  const done = [];
  for (const job of jobs) {
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: job.width, height: job.height, deviceScaleFactor: job.scale, mobile: false,
    });
    await cdp.send('Emulation.setDefaultBackgroundColorOverride', job.transparent
      ? { color: { r: 0, g: 0, b: 0, a: 0 } } : {});
    await page.goto(pathToFileURL(path.join(pagesDir, job.page)).href);
    await page.waitForFunction(() => window.READY === true, null, { timeout: 30000 });
    // Two frames, so the fonts and backdrop filters are painted.
    await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true, captureBeyondViewport: false });
    const out = path.join(outDir, job.out);
    fs.writeFileSync(out, Buffer.from(shot.data, 'base64'));
    log(`rendered ${job.page} -> ${out}`);
    done.push(job.out);
  }
  await cdp.send('Emulation.clearDeviceMetricsOverride');
  await cdp.send('Emulation.setDefaultBackgroundColorOverride', {});
  return { rendered: done };
};
