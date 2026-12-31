const { test, expect, openGame, openBriefing, createGame, graphql, snapshot } = require('./helpers.cjs');
const { checkUnloadedInfantry, startWithLoadedTruck } = require('./unloaded-infantry.cjs');

test('surrender reveals enemy truck passengers for inspection', async ({ page, browser, baseURL }) => {
  const host = await browser.newContext({ baseURL });
  try {
    const { id } = await startWithLoadedTruck(host, page);
    await graphql(page, `mutation { resignGame(id: ${JSON.stringify(id)}) { id } }`);
    await page.goto(`/game/${id}`);
    await page.getByRole('button', { name: 'return to battlefield' }).click();
    await page.getByRole('button', { name: /truck 4, cargo: 2/ }).click();
    const cargo = page.getByRole('list', { name: 'carried cargo' });
    await expect(cargo.getByRole('button')).toHaveCount(2);
    await cargo.getByRole('button', { name: /infantry 1$/ }).click();
    await expect(page.getByRole('region', { name: /infantry 1$/ })).toBeVisible();
  } finally {
    await host.close();
  }
});

test('home, about, and create-lobby form', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('button', { name: 'create a lobby', exact: true })).toBeVisible();
  await snapshot(page, 'home');
  await page.getByRole('button', { name: 'about', exact: true }).click();
  await expect(page.getByRole('dialog')).toBeVisible();
  await snapshot(page, 'about');
  await page.keyboard.press('Escape');
  await expect(page.getByRole('dialog')).toHaveCount(0);
  await page.getByRole('button', { name: 'create a lobby', exact: true }).click();
  await expect(page.getByLabel('user name')).toBeVisible();
  await snapshot(page, 'create-lobby');
});

for (const [outcome, json] of [
  ['success', { data: { createLobby: { id: 'a'.repeat(32) } } }],
  ['failure', { errors: [{ message: 'previous lobby failed' }] }],
]) {
  test(`late lobby creation ${outcome} leaves the new submission pending`, async ({ page }) => {
    const pending = [];
    await page.route('**/graphql', route => {
      const query = route.request().postDataJSON()?.query ?? '';
      if (!/\bcreateLobby\s*\(/.test(query)) return route.continue();
      pending.push(route);
    });

    const create = page.getByRole('button', { name: 'create lobby', exact: true });
    const lobbyName = page.getByLabel('lobby name');
    const submit = async name => {
      await page.getByRole('button', { name: 'create a lobby', exact: true }).click();
      await page.getByLabel('user name').fill('commander');
      await lobbyName.fill(name);
      await create.click();
      await expect(create).toBeDisabled();
    };

    await page.goto('/');
    await submit('previous');
    await page.goBack();
    await submit('current');
    await expect.poll(() => pending.length).toBe(2);

    const [previous, current] = pending;
    const finished = page.waitForEvent('requestfinished', request => request === previous.request());
    await previous.fulfill({ json });
    await finished;
    // Give Elm a render frame after delivery before checking for stale changes.
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await expect(page).toHaveURL(/\/new$/);
    await expect(create).toBeDisabled();
    await expect(lobbyName).toHaveValue('current');
    await expect(page.getByRole('status')).toHaveCount(0);

    await current.fulfill({ json: { errors: [{ message: 'current lobby failed' }] } });
    await expect(page.getByRole('status')).toHaveText('current lobby failed');
    await expect(create).toBeEnabled();
  });
}

test('create a real lobby, choose a map, and start a game', async ({ page, request }) => {
  await page.goto('/new');
  const otherTab = await page.context().newPage();
  // Fetch in the isolated request fixture so the browser receives Set-Cookie only on delivery.
  let pending;
  await otherTab.route('**/graphql', async route => {
    const original = route.request();
    if (!/\bmatchMaking\s*\{/.test(original.postDataJSON()?.query ?? '')) return route.continue();
    const response = await request.fetch(original, { headers: await original.allHeaders() });
    pending = { route, response };
  });
  await otherTab.goto('/match-making');
  await expect.poll(() => pending?.response.status()).toBe(200);
  expect(pending.response.headers()['set-cookie']).toBeTruthy();

  await page.getByLabel('user name').fill('commander');
  await page.getByLabel('lobby name').fill('visual patrol');
  await page.getByRole('button', { name: 'create lobby', exact: true }).click();
  await expect(page).toHaveURL(/\/lobby\/[0-9a-f]+$/);
  await snapshot(page, 'lobby');
  await test.step('a late matchmaking response in another tab preserves host access', async () => {
    const id = JSON.stringify(page.url().split('/').pop());
    const membership = async () => (await graphql(page, `{ lobby(id: ${id}) { isHost isMember } }`)).lobby;
    await expect(membership()).resolves.toEqual({ isHost: true, isMember: true });
    const { route, response } = pending;
    const delivered = otherTab.waitForEvent('requestfinished', finished => finished === route.request());
    await route.fulfill({ response });
    await delivered;
    await expect(otherTab.getByRole('button', { name: 'find a game' })).toBeVisible();
    await otherTab.close();
    await page.reload();
    await expect(membership()).resolves.toEqual({ isHost: true, isMember: true });
  });
  await page.getByRole('button', { name: 'choose map', exact: true }).click();
  await expect(page.getByLabel('search maps')).toBeVisible();
  await snapshot(page, 'map-picker');
  await page.getByRole('button', { name: 'use this map', exact: true }).click();
  const opponent = page.getByLabel('player 2');
  await test.step('the single ai choice survives a lobby reload', async () => {
    await expect(opponent.locator('option')).toHaveText(['human', 'ai']);
    await opponent.selectOption({ label: 'ai' });
    await expect(page.getByRole('button', { name: 'start game', exact: true })).toBeEnabled();
    await page.reload();
    await expect(opponent.locator('option:checked')).toHaveText('ai');
  });
  await page.getByRole('button', { name: 'start game', exact: true }).click();
  await expect(page).toHaveURL(/\/game\/[0-9a-f]+$/);
  await expect(page.getByRole('group', { name: 'battlefield', exact: true })).toBeVisible();
  await snapshot(page, 'started-game');
  await test.step('the ai responds to the first submitted turn', async () => {
    const id = JSON.stringify(page.url().split('/').pop());
    await page.getByRole('button', { name: 'submit turn', exact: true }).click();
    const warning = page.getByRole('dialog', { name: 'units without orders', exact: true });
    await warning.getByRole('button', { name: 'submit anyway', exact: true }).click();
    await expect.poll(async () => {
      const { game } = await graphql(page, `{ game(id: ${id}) { turnNumber } }`);
      return game.turnNumber;
    }).toBe(2);
  });
});

test('battlefield, selected tank, orders, and settings', async ({ page }) => {
  await openGame(page);
  await snapshot(page, 'battlefield');
  await page.getByRole('button', { name: /tank 11$/ }).click();
  await snapshot(page, 'selected-tank');
  // Keep the pointer off the map when the order menu disappears.
  await page.getByRole('button', { name: /^move \(m\)$/ }).press('Enter');
  await snapshot(page, 'movement-planning');
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: 'menu', exact: true }).click();
  await page.getByRole('button', { name: 'settings', exact: true }).click();
  await expect(page.locator('#settings')).toBeVisible();
  await snapshot(page, 'settings-dialogs');
  await page.getByRole('tab', { name: 'audio', exact: true }).click();
  await snapshot(page, 'settings-audio');
  await page.keyboard.press('Escape');
  await expect(page.locator('#settings')).toHaveCount(0);

  const viewControls = page.getByRole('region', { name: 'view controls' });
  const overview = viewControls.getByText('100%', { exact: true }).filter({ visible: true });
  await viewControls.getByRole('button', { name: 'zoom in' }).click();
  await expect(overview).toHaveCount(0);
  await viewControls.getByRole('button', { name: 'reset view', exact: true }).press('Enter');
  await expect(overview).toBeVisible();

  const surrender = page.getByRole('button', { name: 'surrender', exact: true });
  await surrender.press('Enter');
  await expect(page.getByRole('dialog')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('dialog')).toHaveCount(0);
  await expect(surrender).toBeFocused();

  await page.getByRole('button', { name: 'menu', exact: true }).click();
  const openDevPanel = page.getByRole('button', { name: 'dev panel', exact: true });
  await openDevPanel.click();
  const devPanel = page.getByRole('dialog', { name: 'dev panel', exact: true });
  await expect(devPanel.getByRole('heading', { name: 'dev panel' })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(devPanel).toHaveCount(0);
  await expect(openDevPanel).toBeVisible();
});

test('dev panel keeps its size when switching tabs', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('button', { name: 'create a lobby', exact: true })).toBeVisible();
  await page.evaluate(() => document.fonts.ready);
  await page.keyboard.press('Backquote');
  const devPanel = page.getByRole('dialog', { name: 'dev panel', exact: true });
  await expect(devPanel.getByText('no errors', { exact: true })).toBeVisible();
  const bounds = await devPanel.boundingBox();

  await devPanel.getByRole('tab', { name: 'features', exact: true }).click();
  await expect(devPanel.getByRole('tabpanel', { name: 'features' })).toBeVisible();
  await expect(devPanel.getByRole('checkbox', { name: /^ai checkpoint / })).toHaveCount(0);
  await expect(devPanel.getByRole('checkbox', { name: /^(board tilt|crt battlefield|combat facing)$/ })).toHaveCount(0);
  expect(await devPanel.boundingBox()).toEqual(bounds);
});

test('Escape closes the order guide and keeps the order menu open', async ({ page }) => {
  await openGame(page);
  await page.getByRole('button', { name: /tank 11$/ }).press('Enter');
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  await orders.getByRole('button', { name: 'about orders' }).click();
  const guide = page.getByRole('dialog', { name: 'orders', exact: true });
  await expect(guide).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(guide).toBeHidden();
  await expect(orders).toBeVisible();
});

test('closing the order menu keeps the selected unit in the inspector', async ({ page }) => {
  await openGame(page);
  const tank = page.getByRole('button', { name: /tank 11$/ });
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  const panel = page.getByRole('complementary', { name: 'game panel' });
  const details = panel.getByRole('region', { name: /tank 11$/ });
  const navigation = page.getByLabel('battlefield navigation', { exact: true });

  const dismiss = [
    () => orders.getByRole('button', { name: 'close order menu' }).click(),
    () => orders.getByRole('button', { name: 'cancel (esc)', exact: true }).press('Enter'),
    () => orders.getByRole('button', { name: /^move \(m\)$/ }).press('Escape'),
  ];
  for (const closeOrders of dismiss) {
    await tank.press('Enter');
    await expect(orders).toBeVisible();
    await closeOrders();
    await expect(orders).toBeHidden();
    await expect(details).toBeVisible();
    await expect(navigation).toBeFocused();
  }

  await page.keyboard.press('Escape');
  await expect(panel).toBeHidden();
});

test('units without orders excludes units with a saved order', async ({ page }) => {
  await openGame(page);
  await page.getByRole('button', { name: /tank 11$/ }).click();
  await page.keyboard.press('h');
  await page.getByRole('button', { name: 'submit turn', exact: true }).click();

  const dialog = page.getByRole('dialog', { name: 'units without orders', exact: true });
  const units = dialog.getByRole('list', { name: 'units that will hold position' });
  await expect(units.getByRole('listitem').first()).toBeVisible();
  await expect(units.getByRole('listitem').filter({ hasText: /tank/ })).toHaveCount(0);
  await expect(dialog.getByRole('button', { name: 'submit anyway' })).toBeInViewport({ ratio: 1 });
  await dialog.getByRole('button', { name: 'keep planning' }).press('Enter');
  await expect(dialog).toHaveCount(0);
  await page.getByRole('button', { name: 'submit turn', exact: true }).click();
  await expect(dialog).toBeVisible();
});

test('turn controls keep their size and position during playback', async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  await battlefield.getByRole('button', { name: /tank 11$/ }).click();
  await page.keyboard.press('m');
  await battlefield.getByRole('button', { name: 'move to (5, 8)', exact: true }).press('Enter');
  await page.evaluate(() => document.fonts.ready);

  const controls = page.getByRole('region', { name: 'game controls', exact: true });
  const submit = controls.getByRole('button', { name: 'submit turn', exact: true });
  const initialControls = await controls.boundingBox();
  const initialSubmit = await submit.boundingBox();

  await submit.click();
  await page.getByRole('button', { name: 'submit anyway', exact: true }).click();

  const playing = controls.getByRole('button', { name: 'playing turn…', exact: true });
  expect(await playing.boundingBox()).toEqual(initialSubmit);
  expect(await controls.boundingBox()).toEqual(initialControls);
});

test('depot selection, cargo checkbox names, and saved order labels', async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const stock = battlefield.getByRole('button', { name: /^supply depot · / }).first();
  const tank = battlefield.getByRole('button', { name: /tank 11$/ });
  const panel = page.getByRole('complementary', { name: 'game panel' });
  const supplyDepot = panel.getByRole('region', { name: 'supply depot', exact: true });

  await stock.click();
  await expect(supplyDepot).toBeVisible();

  await tank.click();
  await page.keyboard.press('m');
  await expect(battlefield.getByRole('button', { name: 'move to (2, 8)', exact: true })).toBeVisible();
  await stock.click();

  const saved = battlefield.locator('polyline[stroke-dasharray="2 1"]');
  await expect(saved).toHaveAttribute('points', / 40,136$/);

  await page.getByRole('button', { name: 'revoke order', exact: true }).click();
  await tank.click();
  await page.keyboard.press('a');
  await expect(battlefield.getByRole('button', { name: 'attack move to (2, 8)', exact: true })).toBeVisible();
  await stock.press('Enter');
  await expect(battlefield.getByLabel('choose attack move final direction')).toBeVisible();

  await test.step('cargo names track partial loads and conceal unseen stock', async () => {
    let depotStock = { current: 384, maximum: 768 };
    await page.route('**/graphql', async route => {
      const query = route.request().postDataJSON()?.query ?? '';
      if (!/\bgameEntry\s*\(/.test(query)) return route.continue();
      const response = await route.fetch();
      const json = await response.json();
      const { buildings } = json.data.gameEntry.snapshot.scenario;
      buildings.find(({ position }) => position.x === 2 && position.y === 8).stock = depotStock;
      await route.fulfill({ response, json });
    });

    const openPicker = async () => {
      await page.reload();
      await battlefield.getByRole('button', { name: /truck 4$/ }).click();
      await page.keyboard.press('m');
      await battlefield.getByRole('button', { name: 'move to (2, 8)', exact: true }).press('Enter');
    };
    const picker = page.getByRole('dialog', { name: 'load supply crates' });
    const crates = picker.getByRole('checkbox');
    const full = 'supply crate, 256 / 256 supplies';
    const partial = 'supply crate, 128 / 256 supplies';
    await openPicker();
    await expect(crates.first()).toHaveAccessibleName(full);
    await expect(crates.nth(1)).toHaveAccessibleName(partial);
    await crates.nth(1).press('Space');
    await expect(crates.nth(1)).toBeChecked();
    await expect(crates.nth(1)).toBeFocused();
    await expect(crates.nth(1)).toHaveAccessibleName(full);
    await expect(crates.first()).toHaveAccessibleName(partial);
    await picker.getByRole('button', { name: 'load cargo' }).click();
    await expect(panel.getByRole('heading', { name: 'cargo run', exact: true })).toBeVisible();

    depotStock = null;
    await openPicker();
    await expect(crates.first()).toHaveAccessibleName('supply crate, stock outside sight, cargo 1');
    await expect(crates.nth(1)).toHaveAccessibleName('supply crate, stock outside sight, cargo 2');
  });

  await test.step('saved indirect fire shows just the action above revoke order', async () => {
    await page.reload();
    await battlefield.getByRole('button', { name: /field gun 12$/ }).click();
    await page.keyboard.press('i');
    await battlefield.getByRole('button', { name: /^fire indirectly at / }).first().press('Enter');
    const summary = panel.getByRole('heading', { name: 'indirect fire', exact: true });
    const revoke = panel.getByRole('button', { name: 'revoke order' });
    await expect(summary).toBeVisible();
    await expect(revoke).toBeVisible();
    await expect(panel).not.toContainText('choose any tile in range');
    const bounds = await summary.boundingBox();
    expect(bounds.y + bounds.height).toBeLessThanOrEqual((await revoke.boundingBox()).y);
    await revoke.click();
    await expect(summary).toHaveCount(0);
  });
});

test('first-game briefing and turn introduction', async ({ page }) => {
  const url = await createGame(page);
  const briefing = await openBriefing(page, url);
  const depot = briefing.getByRole('button', { name: /use a supply depot/ });
  const dismiss = briefing.getByRole('button', { name: /got it/ });
  await expect(briefing.getByRole('heading', { level: 1 })).toBeFocused();
  await expect(depot).toBeVisible();
  await expect(briefing).not.toContainText(/factory|refiner|fuel depot/);
  await snapshot(page, 'welcome-briefing');
  await depot.press('Enter');
  await expect(depot).toHaveAttribute('aria-expanded', 'true');
  await dismiss.press('Escape');
  await expect(depot).toBeFocused();
  await expect(depot).toHaveAttribute('aria-expanded', 'false');
  await depot.click();
  await expect(depot).toHaveAttribute('aria-expanded', 'true');
  await dismiss.click();
  await expect(page.locator('#turn-introduction')).toBeVisible();
  await snapshot(page, 'turn-introduction');
  await page.getByRole('button', { name: 'begin turn', exact: true }).click();
  await expect(page.locator('#turn-introduction')).toHaveCount(0);
});

test('retired and placeholder flags leave the battlefield unchanged', async ({ page }) => {
  await page.addInitScript(() => localStorage.setItem('fightlines.localStorage', JSON.stringify({
    audioMuted: true, welcomeBriefingDismissed: true,
    skipTurnIntroduction: true, features: ['placeholder', 'board-tilt', 'crt-battlefield', 'combat-facing'],
  })));
  await openGame(page);
  await snapshot(page, 'battlefield');
});

test('matchmaking room opens by default and preserves the queue on reload', async ({ page }) => {
  const traffic = { joins: 0, heartbeats: 0, room: 0, alerts: 0, verification: 0 };
  page.on('request', request => {
    if (!new URL(request.url()).pathname.endsWith('/graphql')) return;
    const query = request.postDataJSON()?.query ?? '';
    if (/\bjoinMatchMaking\s*\(/.test(query)) traffic.joins++;
    if (/\bpollMatchMaking\s*\(/.test(query)) traffic.heartbeats++;
    if (/\bmatchmakingRoom\s*\(/.test(query)) traffic.room++;
    if (/\bmatchmakingTextAlert\b/.test(query)) traffic.alerts++;
    if (/\brequestMatchmakingTextAlertCode\s*\(/.test(query)) traffic.verification++;
  });

  await page.clock.install();
  await page.goto('/match-making');
  await page.getByLabel('user name', { exact: true }).fill('commander');
  const findGame = page.getByRole('button', { name: 'find a game', exact: true });
  const leaveQueue = page.getByRole('button', { name: 'leave queue', exact: true });
  const chat = page.getByRole('heading', { name: 'matchmaking chat', exact: true });
  const stillWaiting = page.getByRole('heading', { name: 'still waiting?', exact: true });
  const textMe = page.getByRole('button', { name: 'text me', exact: true });
  const dialog = page.getByRole('dialog', { name: 'get a text alert', exact: true });

  await expect.poll(() => traffic.alerts).toBeGreaterThan(0);
  await findGame.click();
  await expect(leaveQueue).toBeEnabled();
  await expect(chat).toBeVisible();
  await expect(textMe).toHaveCount(0);
  await expect.poll(() => traffic.room).toBeGreaterThan(0);

  await page.clock.fastForward(31_000);
  await expect.poll(() => traffic.heartbeats).toBeGreaterThan(0);
  await expect(stillWaiting).toBeVisible();
  const playAi = page.getByRole('button', { name: 'play vs. ai', exact: true });
  await expect(playAi).toBeEnabled();
  await expect(playAi).toHaveAccessibleDescription('start a match against an ai opponent.');
  await textMe.click();
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('status')).toHaveText('text alerts are currently unavailable.');
  await dialog.getByRole('button', { name: 'close', exact: true }).click();
  await expect(textMe).toBeFocused();

  const beforeReload = { ...traffic };
  await page.reload();
  await expect(leaveQueue).toBeEnabled();
  await expect(chat).toBeVisible();
  await page.clock.fastForward(3_000);
  await expect.poll(() => traffic.heartbeats).toBeGreaterThan(beforeReload.heartbeats);
  await expect.poll(() => traffic.room).toBeGreaterThan(beforeReload.room);
  expect(traffic).toMatchObject({ joins: 1, verification: 0 });
  await leaveQueue.click();
  await expect(findGame).toBeEnabled();
});

test('matchmaking entry refreshes text alerts while visible', async ({ page }) => {
  let alertChecks = 0;
  let alert = { revision: 1, status: 'AWAITING_VERIFICATION' };
  const releaseExpiry = Promise.withResolvers();
  const setTabHidden = hidden => page.evaluate(value => {
    Object.defineProperty(document, 'hidden', { configurable: true, value });
    document.dispatchEvent(new Event('visibilitychange'));
  }, hidden);
  const waitForDeploymentCheck = () => page.waitForResponse(response => {
    const query = response.request().postDataJSON()?.query ?? '';
    return /\bdeploymentStatus\b/.test(query);
  });

  await page.addInitScript(() => {
    Object.defineProperty(document, 'hidden', { configurable: true, value: true });
  });
  await page.route('**/graphql', async route => {
    const query = route.request().postDataJSON()?.query ?? '';
    if (!/\bmatchmakingTextAlert\b/.test(query)) return route.continue();
    alertChecks++;
    if (alertChecks === 2) await releaseExpiry.promise;
    return route.fulfill({ json: { data: { matchmakingTextAlert: alert } } });
  });

  try {
    await page.clock.install();
    await page.goto('/match-making');
    const finishSetup = page.getByRole('button', { name: 'finish text alert setup', exact: true });
    const manageAlert = page.getByRole('button', { name: 'manage text alert', exact: true });
    const dialog = page.getByRole('dialog', { name: 'get a text alert', exact: true });
    const code = dialog.getByLabel('six-digit verification code', { exact: true });
    await expect(page.getByRole('button', { name: 'find a game', exact: true })).toBeEnabled();
    const initialDeploymentCheck = waitForDeploymentCheck();
    await page.clock.fastForward(10_000);
    await initialDeploymentCheck;
    expect(alertChecks).toBe(0);

    await setTabHidden(false);
    await finishSetup.click();
    await code.fill('123');

    await page.clock.fastForward(10_000);
    await expect.poll(() => alertChecks).toBe(2);
    await expect(code).toBeFocused();
    await expect(code).toHaveValue('123');
    alert = { ...alert, status: 'INACTIVE' };
    releaseExpiry.resolve();
    await expect(dialog.getByText('your text alert is off.', { exact: true })).toBeVisible();
    await dialog.getByRole('button', { name: 'close', exact: true }).click();
    await expect(finishSetup).toHaveCount(0);

    await setTabHidden(true);
    alert = { revision: 2, status: 'ACTIVE' };
    const deploymentCheck = waitForDeploymentCheck();
    await page.clock.fastForward(30_000);
    await deploymentCheck;
    expect(alertChecks).toBe(2);

    await setTabHidden(false);
    await expect(manageAlert).toBeVisible({ timeout: 2_000 });
    expect(alertChecks).toBe(3);

    alert = { revision: 3, status: 'INACTIVE' };
    await page.clock.fastForward(10_000);
    await expect(manageAlert).toHaveCount(0);
  } finally {
    releaseExpiry.resolve();
  }
});

const alertLookupQuery = /\bmatchmakingTextAlert\b/;
const alertRetirementTest = test.extend({
  expectedHttpError: {
    matches: response =>
      response.status() === 410
      && new URL(response.url()).pathname === '/graphql'
      && alertLookupQuery.test(response.request().postDataJSON()?.query ?? ''),
  },
});

alertRetirementTest('matchmaking entry recovers alert controls after its release retires', async ({ page }) => {
  let alertChecks = 0;
  await page.route('**/graphql', async route => {
    const query = route.request().postDataJSON()?.query ?? '';
    if (!alertLookupQuery.test(query)) return route.continue();
    alertChecks++;
    if (alertChecks === 2) return route.fulfill({ status: 410 });
    const status = alertChecks === 1 ? 'ACTIVE' : 'INACTIVE';
    return route.fulfill({
      json: { data: { matchmakingTextAlert: { revision: alertChecks, status } } },
    });
  });

  await page.clock.install();
  await page.goto('/match-making');
  const manageAlert = page.getByRole('button', { name: 'manage text alert', exact: true });
  await expect(manageAlert).toBeVisible();
  const reloaded = page.waitForRequest(request =>
    request.isNavigationRequest() && new URL(request.url()).pathname === '/match-making'
  );
  await page.clock.fastForward(10_000);
  await reloaded;
  await expect.poll(() => alertChecks).toBe(3);
  await expect(manageAlert).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'find a game', exact: true })).toBeEnabled();
});

test('CRT overlays stay on the battlefield across desktop and mobile', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await openGame(page);
  const viewport = page.getByLabel('battlefield navigation', { exact: true });
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const turnLabel = page.getByLabel('game header', { exact: true }).getByRole('status');
  const menuButton = page.getByRole('button', { name: 'menu', exact: true });
  const crtBackground = () =>
    viewport.evaluate(element => getComputedStyle(element, '::after').backgroundImage);

  await expect.poll(crtBackground).toContain('repeating-linear-gradient');
  await expect(turnLabel).toHaveCSS('text-shadow', 'none');
  await expect(menuButton).toHaveCSS('text-shadow', 'none');
  expect(await viewport.evaluate(element => getComputedStyle(element, '::after').animationName)).toBe('none');
  await battlefield.getByRole('button', { name: /tank 11$/ }).click();
  await expect(page.getByRole('button', { name: /^move \(m\)$/ })).toBeVisible();

  await page.reload();
  await expect.poll(crtBackground).toContain('repeating-linear-gradient');
  await page.setViewportSize({ width: 852, height: 393 });
  await expect(page.getByLabel('mobile battlefield', { exact: true })).toBeVisible();
  await expect.poll(crtBackground).toContain('repeating-linear-gradient');
  await expect(turnLabel).toHaveCSS('text-shadow', 'none');
  await expect(menuButton).toHaveCSS('text-shadow', 'none');
});

async function checkCombatFacing(page) {
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const tank = battlefield.getByRole('button', { name: /tank 11$/ });
  const saved = battlefield.locator('polyline[stroke-dasharray="2 1"]');
  const attackFront = battlefield.locator('[data-combat-facing="attack move"]');
  const visibleEdge = attackFront.locator(':scope > path');
  const outline = attackFront.locator(':scope > g[stroke-width="1.77"] > path');
  const classicPath = 'M .64 .55 L 8 -.9 L 15.36 .55';
  const outlinedPath = 'M 1.15 .7 L 8 -2.1 L 14.85 .7';

  await test.step('Enter at the starting square chooses a facing without drawing a route', async () => {
    await tank.click();
    await page.keyboard.press('a');
    await page.keyboard.press('Enter');
    await expect(battlefield.locator('[data-attack-direction]')).toHaveCount(4);
    await page.keyboard.press('ArrowLeft');
    await expect(visibleEdge).toHaveAttribute('transform', 'rotate(270 8 8)');
    await expect(saved).toHaveCount(0);
    await page.getByRole('button', { name: 'revoke order', exact: true }).click();
    await expect(attackFront).toHaveCount(0);
  });

  await tank.click();
  await page.keyboard.press('a');
  await battlefield.getByRole('button', { name: 'attack move to (5, 8)', exact: true }).press('Enter');
  await battlefield.getByRole('button', { name: 'face north', exact: true }).press('Enter');
  await expect(saved).toHaveAttribute('points', '72,136 88,136');
  await expect(visibleEdge).toHaveAttribute('d', classicPath);
  await expect(visibleEdge).toHaveAttribute('transform', 'rotate(90 8 8)');
  await expect(outline).toHaveCount(0);

  await page.keyboard.press('Backquote');
  const devPanel = page.getByRole('dialog', { name: 'dev panel', exact: true });
  await devPanel.getByRole('tab', { name: 'features', exact: true }).click();
  const outlined = devPanel.getByRole('checkbox', { name: 'outlined combat facing', exact: true });
  await expect(outlined).not.toBeChecked();

  await outlined.check();
  await expect(visibleEdge).toHaveAttribute('d', outlinedPath);
  await expect(visibleEdge).toHaveAttribute('transform', 'rotate(90 8 8)');
  await expect(outline).toHaveAttribute('d', outlinedPath);
  await outlined.uncheck();
  await expect(visibleEdge).toHaveAttribute('d', classicPath);
  await expect(outline).toHaveCount(0);
  await outlined.check();

  await devPanel.getByRole('button', { name: 'done', exact: true }).click();
  await page.getByRole('button', { name: 'revoke order', exact: true }).click();
  await tank.click();
  await page.keyboard.press('a');
  // A route that starts east, north, east has a diagonal opening front.
  await page.keyboard.press('ArrowRight');
  await page.keyboard.press('ArrowUp');
  await page.keyboard.press('ArrowRight');
  await page.keyboard.press('Enter');
  await battlefield.getByRole('button', { name: 'face north', exact: true }).press('Enter');
  await expect(saved).toHaveAttribute('points', '72,136 88,136 88,120 104,120');
  const outlinedCorner = '7.8,.25 17.35,-1.35 15.75,8.2';
  await expect(attackFront.locator(':scope > polyline')).toHaveAttribute('points', outlinedCorner);
  await expect(attackFront.locator(':scope > g[stroke-width="1.77"] > polyline'))
    .toHaveAttribute('points', outlinedCorner);
}

test('wheel zoom and orders follow the tilted battlefield with combat facing', async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const transform = () => battlefield.evaluate(element => getComputedStyle(element.parentElement).transform);
  await expect.poll(transform).toMatch(/^matrix3d\(/);

  const tank = battlefield.getByRole('button', { name: /tank 11$/ });
  const beforeZoom = await tank.boundingBox();
  const anchor = {
    x: beforeZoom.x + beforeZoom.width / 2,
    y: beforeZoom.y + beforeZoom.height / 2,
  };
  await page.mouse.move(anchor.x, anchor.y);
  await page.mouse.wheel(0, -100);
  await expect.poll(async () => (await tank.boundingBox()).width).toBeGreaterThan(beforeZoom.width);
  const afterZoom = await tank.boundingBox();
  expect(Math.abs(afterZoom.x + afterZoom.width / 2 - anchor.x)).toBeLessThan(1);
  expect(Math.abs(afterZoom.y + afterZoom.height / 2 - anchor.y)).toBeLessThan(1);

  await tank.click();
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  await expect(orders).toBeVisible();
  expect((await orders.boundingBox()).x).toBeGreaterThan((await tank.boundingBox()).x);
  await orders.getByRole('button', { name: /^move \(m\)$/ }).click();
  await battlefield.getByRole('button', { name: 'move to (5, 8)', exact: true }).click();
  await expect(battlefield.locator('polyline[stroke-dasharray="2 1"]')).toHaveAttribute('points', '72,136 88,136');

  await page.reload();
  await expect.poll(transform).toMatch(/^matrix3d\(/);

  await test.step('combat facing defaults to the classic attack marker', async () => {
    await checkCombatFacing(page);
  });
});

test('order unloaded infantry, hold, and cancel the truck order', checkUnloadedInfantry);

test('period brings an off-screen unit into view and leaves visible units in place', async ({ page }) => {
  await openGame(page);
  const first = page.getByRole('button', { name: /infantry 1$/ });
  const second = page.getByRole('button', { name: /infantry 2$/ });
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  const panel = page.getByRole('complementary', { name: 'game panel' });
  const { width, height } = page.viewportSize();
  await page.mouse.move(width * 0.8, height / 2);
  await page.mouse.down();
  await page.mouse.move(20, height / 2, { steps: 10 });
  await page.mouse.up();
  await expect(first).not.toBeInViewport();

  await page.keyboard.press('.');
  await expect(panel.getByRole('region', { name: /infantry 1$/ })).toBeVisible();
  await expect(first).toBeInViewport({ ratio: 1 });
  await expect(orders).toBeInViewport({ ratio: 1 });
  await expect(orders.getByRole('button', { name: /^move \(m\)$/ })).toBeInViewport();

  await expect(second).toBeInViewport({ ratio: 1 });
  const before = await second.boundingBox();
  await page.keyboard.press('.');
  await expect(panel.getByRole('region', { name: /infantry 2$/ })).toBeVisible();
  await second.click({ trial: true });
  expect(await second.boundingBox()).toEqual(before);
});

test('period pans a unit out from under the desktop header', async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const first = battlefield.getByRole('button', { name: /infantry 1$/ });
  const second = battlefield.getByRole('button', { name: /infantry 2$/ });
  const header = page.getByRole('region', { name: 'game header', exact: true });
  const panel = page.getByRole('complementary', { name: 'game panel' });

  async function panUnitTo(unit, target) {
    const box = await unit.boundingBox();
    const { width, height } = page.viewportSize();
    // Start on the map to the left of the open order menu.
    const start = { x: width * 0.35, y: height * 0.85 };
    await page.mouse.move(start.x, start.y);
    await page.mouse.down();
    await page.mouse.move(
      start.x + target.x - (box.x + box.width / 2),
      start.y + target.y - (box.y + box.height / 2),
      { steps: 10 },
    );
    await page.mouse.up();
  }

  const hitTarget = unit => unit.evaluate(element => {
    const box = element.getBoundingClientRect();
    const hit = document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2);
    if (hit?.closest('[aria-label="game header"]')) return 'header';
    return element.contains(hit) ? 'unit' : 'other';
  });

  const initial = await first.boundingBox();
  // Zoom out until a whole tile fits under the header.
  for (let press = 0; press < 8; press++) await page.keyboard.press('-');
  await expect.poll(async () => (await first.boundingBox()).height).toBeLessThan(initial.height / 2);
  const headerBox = await header.boundingBox();
  const headerCenterY = headerBox.y + headerBox.height / 2;
  await panUnitTo(first, { x: headerBox.x + headerBox.width / 2, y: headerCenterY });
  await expect(first).toBeInViewport({ ratio: 1 });
  await expect.poll(() => hitTarget(first)).toBe('header');
  const covered = await first.boundingBox();
  expect(covered.y).toBeGreaterThanOrEqual(headerBox.y);
  expect(covered.y + covered.height).toBeLessThanOrEqual(headerBox.y + headerBox.height);

  await page.keyboard.press('.');
  await expect(panel.getByRole('region', { name: /infantry 1$/ })).toBeVisible();
  await expect.poll(() => hitTarget(first)).toBe('unit');

  // At the same height, a unit beside the header should stay in place.
  await panUnitTo(second, { x: headerBox.x / 2, y: headerCenterY });
  await expect(second).toBeInViewport({ ratio: 1 });
  await expect.poll(() => hitTarget(second)).toBe('unit');
  const exposed = await second.boundingBox();
  expect(exposed.y + exposed.height).toBeLessThanOrEqual(headerBox.y + headerBox.height);

  await page.keyboard.press('.');
  await expect(panel.getByRole('region', { name: /infantry 2$/ })).toBeVisible();
  await second.click({ trial: true });
  expect(await second.boundingBox()).toEqual(exposed);
});
