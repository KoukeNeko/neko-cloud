// End-to-end check of a fresh Docker install, the way a user meets it: the setup page in a real
// browser, folders picked from several places (including a second disk mounted under /media), then the photos indexed. Run by CI (see ci.yml):
//   node deploy/e2e.mjs http://127.0.0.1:8080 <screenshot dir>
// Expects /media to hold photos/ (with 2024/), music/, extra/ and disk2/ (a separate mount); see the CI step that makes them.
import { chromium } from "playwright";
import { mkdirSync } from "node:fs";

const base = process.argv[2] ?? "http://127.0.0.1:8080";
const out = process.argv[3] ?? "e2e-shots";
mkdirSync(out, { recursive: true });
const user = { username: "admin", password: "e2e correct horse" };
const assert = (ok, msg) => { if (!ok) throw new Error("FAIL: " + msg); console.log("ok:", msg); };

const browser = await chromium.launch();
try {
  for (const [name, viewport] of [["desktop", { width: 1440, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
    const page = await browser.newPage({ viewport, colorScheme: name === "desktop" ? "light" : "dark" });
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    const shot = (s) => page.screenshot({ path: `${out}/${name}-${s}.png` });
    await page.goto(base + "/");

    if (name === "desktop") {
      // 1. First visit: create the admin account; setup follows on its own.
      await page.fill("[name=username]", user.username);
      await page.fill("[name=password]", user.password);
      await shot("0-create-admin");
      await page.click("#gateForm .btn.pri");
      await page.waitForSelector(".wz-steps");
      assert(page.url().endsWith("#/welcome"), "setup opens after the admin account");
      await shot("1-folders");

      // 2. Pick from several places like a file manager: open a folder, tick inside it, go back up by the path bar.
      const row = (n) => page.locator(".wz-list li", { hasText: n });
      await row("music").locator("input").check();
      await row("photos").locator("[data-open]").click();
      await page.waitForSelector(".wz-crumbs [aria-current] >> text=photos");
      await row("2024").locator("input").check();
      await page.locator("#wzHere").click(); // photos/ nests with photos/2024: refused
      assert(!(await page.locator("#wzHere").isChecked()), "a parent of a picked folder is refused");
      await page.click(".wz-crumbs [data-go='/media']");
      await page.waitForSelector(".wz-crumbs [aria-current] >> text=media");
      assert(await row("music").locator("input").isChecked(), "picks survive moving between folders");
      await row("disk2").locator("input").check(); // the folder mounted by docker-compose.override.yml
      await page.waitForFunction(() => document.querySelectorAll(".wz-picked li").length === 3);
      assert((await page.textContent("#wzAdd")).includes("3"), "the button counts 3 folders picked across places");
      await shot("2-picked");

      // 3. Add, then the devices step.
      await page.click("#wzAdd");
      await page.waitForSelector(".wz-dev");
      assert(!(await page.locator("#toast.show").count()), "the folder step's warning is gone on the devices step");
      await shot("3-devices");
      await page.click("#wzDone");
      await page.waitForURL(/#\/photos/);
    } else {
      await page.fill("[name=username]", user.username);
      await page.fill("[name=password]", user.password);
      await page.click("#gateForm .btn.pri");
      await page.waitForSelector("#app:not([hidden])");
      await page.goto(base + "/#/welcome");
      await page.waitForSelector(".wz-steps");
      // photos/ holds the photos/2024 library now: it can't be added on top of it.
      const photos = page.locator(".wz-list li", { hasText: "photos" });
      assert(await photos.locator("input").isDisabled(), "a folder around an existing library can't be picked");
      assert((await photos.textContent()).includes("包含已加入的資料夾"), "and it says why");
      await page.waitForTimeout(400); // let the card finish rising
      await shot("1-folders-after-setup");
    }
    assert(errors.length === 0, `no script errors on ${name} (${errors.join("; ")})`);
    await page.close();
  }

  // 4. The server agrees: 3 libraries, and the photos under them get indexed.
  const { token } = await (await fetch(base + "/api/login", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(user) })).json();
  const get = async (p) => (await fetch(base + "/api" + p, { headers: { authorization: "Bearer " + token } })).json();
  const libs = await get("/admin/libraries");
  assert(libs.map((l) => l.path).sort().join() === "/media/disk2,/media/music,/media/photos/2024", "libraries are the 3 picked folders: " + libs.map((l) => l.path));
  let sys;
  for (let i = 0; i < 60; i++) {
    sys = await get("/admin/system");
    if (sys.counts.assets >= 2 && sys.jobs.queued === 0 && sys.jobs.running === 0) break;
    await new Promise((r) => setTimeout(r, 1000));
  }
  assert(sys.counts.assets >= 2, `photos indexed (${sys.counts.assets} assets, jobs ${JSON.stringify(sys.jobs)})`);
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  await page.goto(base + "/");
  await page.fill("[name=username]", user.username);
  await page.fill("[name=password]", user.password);
  await page.click("#gateForm .btn.pri");
  await page.goto(base + "/#/photos");
  await page.waitForTimeout(2500);
  await page.screenshot({ path: `${out}/desktop-4-photos.png` });
} finally {
  await browser.close();
}
