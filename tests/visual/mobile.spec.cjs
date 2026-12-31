const { setTimeout: delay } = require('node:timers/promises');
const { test, expect, openGame, openBriefing, createGame, graphql, snapshot } = require('./helpers.cjs');
const { checkUnloadedInfantry } = require('./unloaded-infantry.cjs');

const interaction = { tag: '@mobile-interaction' };
const gameSession = { tag: '@mobile-game-session' };
const factorySession = { tag: '@mobile-factory' };

test('the header identifies each player’s opponent and fits mobile resources', interaction, async ({ page, browser, baseURL }) => {
  const hostName = 's'.repeat(40);
  const guestName = 'scout';
  const { createLobby } = await graphql(page,
    `mutation { createLobby(name: ${JSON.stringify(hostName)}, lobbyName: "opponent names") { id } }`);
  const id = JSON.stringify(createLobby.id);
  const guest = await browser.newContext({
    baseURL,
    viewport: { width: 667, height: 260 },
    isMobile: true,
    hasTouch: true,
  });

  try {
    const guestPage = await guest.newPage();
    await guestPage.addInitScript(() => {
      localStorage.setItem('fightlines.localStorage', JSON.stringify({
        audioMuted: true,
        welcomeBriefingDismissed: true,
        skipTurnIntroduction: true,
      }));
    });
    await graphql(guestPage, `{ lobby(id: ${id}) { id } }`);
    await graphql(guestPage, `mutation { joinLobby(id: ${id}, name: ${JSON.stringify(guestName)}) { id } }`);
    await graphql(page, `mutation { startGame(id: ${id}) { id } }`);

    // The visual fixture has no income buildings. Supply a cash readout for the phone.
    await guestPage.route('**/graphql', async route => {
      if (!/\bgameEntry\s*\(/.test(route.request().postDataJSON()?.query ?? '')) return route.continue();
      const response = await route.fetch();
      const json = await response.json();
      Object.assign(json.data.gameEntry.snapshot, {
        purse: 12288, cityIncomeEstimate: 1536,
      });
      await route.fulfill({ response, json });
    });

    await page.setViewportSize({ width: 1440, height: 900 });
    for (const [viewer, ownName, opponent] of [[page, hostName, guestName], [guestPage, guestName, hostName]]) {
      await viewer.goto(`/game/${createLobby.id}`);
      const header = viewer.getByRole('region', { name: 'game header' });
      const logo = header.getByAltText('fightlines', { exact: true });
      const menu = header.getByRole('button', { name: 'menu', exact: true });
      const yourName = header.getByText(ownName, { exact: true });
      const opponentName = header.getByText(opponent, { exact: true });
      await expect(yourName).toBeVisible();
      await expect(opponentName).toBeVisible();
      if (viewer === guestPage) {
        const turn = header.getByRole('status');
        const cash = header.getByText('$12,288', { exact: true });
        const centerY = box => box.y + box.height / 2;
        const actions = viewer.getByLabel('turn actions', { exact: true });
        for (const width of [852, 772, 667, 640, 639, 560, 559, 480]) {
          await viewer.setViewportSize({ width, height: 260 });
          await expect(logo).toHaveCount(0);
          await expect(actions).toHaveCSS('height', '54px');
          await expect(turn).toBeInViewport({ ratio: 1 });
          await expect(yourName).toBeInViewport({ ratio: 1 });
          await expect(opponentName).toBeInViewport({ ratio: 1 });
          const you = await yourName.boundingBox();
          const other = await opponentName.boundingBox();
          const turnBox = await turn.boundingBox();
          if (width >= 560) {
            expect(centerY(you)).toBe(centerY(turnBox));
            expect(centerY(other)).toBe(centerY(turnBox));
            expect(you.x + you.width).toBeLessThan(other.x);
          } else {
            expect(you.x).toBe(other.x);
            expect(you.y + you.height).toBeLessThanOrEqual(other.y);
          }
          expect(other.x + other.width).toBeLessThanOrEqual(turnBox.x);
          await expect(cash).toBeInViewport({ ratio: 1 });
          const cashBox = await cash.boundingBox();
          expect(centerY(cashBox)).toBe(centerY(turnBox));
          expect(turnBox.x + turnBox.width).toBeLessThan(cashBox.x);
          await expect(viewer.getByRole('button', { name: 'submit turn' })).toBeInViewport({ ratio: 1 });
        }
      } else {
        await expect(logo).toBeVisible();
        const menuBounds = await menu.boundingBox();
        expect((await yourName.boundingBox()).x).toBeLessThan(menuBounds.x);
        expect((await opponentName.boundingBox()).x).toBeGreaterThan(menuBounds.x);
      }
      await menu.click();
      const dialog = viewer.getByRole('dialog', { name: 'menu', exact: true });
      await expect(dialog).toBeVisible();
      const surrender = dialog.getByRole('button', { name: 'surrender', exact: true });
      if (viewer === guestPage) {
        await expect(surrender).toBeInViewport({ ratio: 1 });
      } else {
        await expect(surrender).toHaveCount(0);
      }
      await expect(dialog.getByText(`opponent · ${opponent}`, { exact: true })).toHaveCount(0);
      await dialog.getByRole('button', { name: 'close', exact: true }).click();
      await expect(menu).toBeFocused();
    }
  } finally {
    await guest.close();
  }
});

test('resize switches the battlefield between desktop and mobile layouts', interaction, async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await openGame(page);

  const mobileBattlefield = page.locator('[aria-label="mobile battlefield"]');
  await expect(mobileBattlefield).toBeHidden();

  await page.setViewportSize({ width: 852, height: 393 });
  await expect(mobileBattlefield).toBeVisible();

  const rotationNotice = page.locator('#mobile-rotation-notice');
  await page.setViewportSize({ width: 393, height: 852 });
  await expect(rotationNotice).toBeVisible();
  await page.setViewportSize({ width: 852, height: 393 });
  await expect(rotationNotice).toHaveCount(0);

  await page.setViewportSize({ width: 1440, height: 900 });
  await expect(mobileBattlefield).toBeHidden();
  await expect(page.getByRole('button', { name: 'menu', exact: true })).toBeVisible();
});

async function swipeUp(page, scrollArea) {
  const bounds = await scrollArea.boundingBox();
  expect(bounds, 'visible scroll area').not.toBeNull();
  const x = bounds.x + bounds.width * 0.75;
  const y = bounds.y + bounds.height * 0.8;
  const distance = bounds.height * 0.6;
  // Send a browser touch gesture so hit testing and native scrolling both run.
  const session = await page.context().newCDPSession(page);
  try {
    await session.send('Input.dispatchTouchEvent', {
      type: 'touchStart', touchPoints: [{ x, y }],
    });
    for (const fraction of [0.25, 0.5, 0.75, 1]) {
      await session.send('Input.dispatchTouchEvent', {
        type: 'touchMove', touchPoints: [{ x, y: y - distance * fraction }],
      });
    }
    await session.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  } finally {
    await session.detach();
  }
}

test('home keeps all menu actions visible in short landscape', interaction, async ({ page }) => {
  await page.goto('/');
  const logo = page.getByRole('heading', { name: 'fightlines', exact: true });
  const menu = page.getByRole('navigation', { name: 'main navigation' });
  const about = menu.getByRole('button', { name: 'about', exact: true });

  for (const viewport of [page.viewportSize(), { width: 667, height: 260 }]) {
    await page.setViewportSize(viewport);
    await expect(logo).toBeInViewport({ ratio: 1 });
    await expect(menu).toBeInViewport({ ratio: 1 });
    await expect(page.locator('blockquote')).toBeInViewport({ ratio: 1 });
    const logoBounds = await logo.boundingBox();
    const menuBounds = await menu.boundingBox();
    expect(menuBounds.x).toBeGreaterThan(logoBounds.x + logoBounds.width);
  }

  await page.setViewportSize({ width: 852, height: 393 });
  await about.tap();
  const dialog = page.getByRole('dialog', { name: 'about fightlines', exact: true });
  await expect(dialog).toHaveCSS('height', '393px');
  const mute = dialog.locator('button[aria-label$="all audio"]');
  await expect(mute).toBeHidden();
  await page.setViewportSize({ width: 1440, height: 900 });
  await expect(dialog).toBeVisible();
  await expect(dialog).not.toHaveCSS('height', '900px');
  await expect(mute).toBeVisible();
  await dialog.getByRole('button', { name: 'close', exact: true }).tap();
  await expect(about).toBeFocused();

  // Resizing on the creation form must not leave Home with its old dimensions.
  await page.getByRole('button', { name: 'create a lobby', exact: true }).tap();
  await expect(page).toHaveURL(/\/new$/);
  await page.setViewportSize({ width: 852, height: 393 });
  await page.goBack();
  await page.getByRole('button', { name: 'feedback', exact: true }).tap();
  const feedback = page.getByRole('dialog', { name: 'feedback', exact: true });
  await expect(feedback.locator('label')).toHaveCSS('flex-grow', '1');
});

test('short landscape lobby keeps setup, chat, and map selection reachable', interaction, async ({ page }) => {
  const { createLobby } = await graphql(page,
    'mutation { createLobby(name: "commander", lobbyName: "landscape patrol") { id } }');
  await page.goto(`/lobby/${createLobby.id}`);
  const chooseMap = page.getByRole('button', { name: 'choose map', exact: true });
  const start = page.getByRole('button', { name: /^start game/ });
  const chat = page.getByRole('textbox', { name: 'chat message' });
  const playersTab = page.getByRole('tab', { name: 'players', exact: true });
  const chatTab = page.getByRole('tab', { name: 'chat', exact: true });
  const send = page.getByRole('button', { name: 'send', exact: true });

  await expect(playersTab).toHaveAttribute('aria-selected', 'true');
  await expect(chat).toBeHidden();
  await page.setViewportSize({ width: 1440, height: 900 });
  await expect(playersTab).toHaveCount(0);
  await expect(chat).toBeVisible();
  await page.setViewportSize({ width: 852, height: 393 });
  await expect(playersTab).toHaveAttribute('aria-selected', 'true');
  await playersTab.focus();
  await page.keyboard.press('ArrowRight');
  await expect(chatTab).toBeFocused();
  await expect(chatTab).toHaveAttribute('aria-selected', 'true');
  await page.keyboard.press('ArrowLeft');
  await expect(playersTab).toBeFocused();

  for (const viewport of [{ width: 852, height: 393 }, { width: 667, height: 260 }]) {
    await page.setViewportSize(viewport);
    await expect(start).toBeInViewport({ ratio: 1 });
    await chooseMap.tap();
    await page.getByLabel('search maps').fill('visual');
    await page.getByRole('button', { name: 'preview visual battlefield', exact: true }).tap();
    const useMap = page.getByRole('button', { name: 'use this map', exact: true });
    await expect(useMap).toBeInViewport({ ratio: 1 });
    await useMap.tap();
    await expect(chooseMap).toBeVisible();
    await page.keyboard.press('c');
    await expect(chatTab).toHaveAttribute('aria-selected', 'true');
    await expect(chat).toBeFocused();
    await expect(chat).toBeInViewport({ ratio: 1 });
    await expect(send).toBeInViewport({ ratio: 1 });
    await expect(start).toBeInViewport({ ratio: 1 });
    await chat.fill(`hello from ${viewport.width}`);
    await send.tap();
    await expect(page.getByRole('paragraph').filter({
      hasText: `commander: hello from ${viewport.width}`,
    })).toBeInViewport();
    await playersTab.tap();
    await expect(chat).toBeHidden();
  }

  const playersPanel = page.getByRole('tabpanel', { name: 'players', exact: true });
  const playerSettings = playersPanel.locator(':scope > div');
  const tabBar = page.getByRole('tablist', { name: 'lobby' });
  await expect(playersPanel.getByRole('heading', { name: 'players', exact: true })).toHaveCount(0);
  const tabBarBounds = await tabBar.boundingBox();
  await swipeUp(page, playerSettings);
  await expect.poll(() => playerSettings.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
  expect(await tabBar.boundingBox()).toEqual(tabBarBounds);

  await page.getByRole('button', { name: 'close lobby', exact: true }).tap();
  const closeDialog = page.getByRole('dialog', { name: 'close lobby?', exact: true });
  await expect(closeDialog).toHaveCSS('height', '260px');
  await closeDialog.getByRole('button', { name: 'cancel', exact: true }).tap();
  await expect(closeDialog).toBeHidden();

  const opponent = page.getByLabel('player 2');
  await expect(opponent.locator('option')).toHaveText(['human', 'ai']);
  await opponent.selectOption({ label: 'ai' });
  await start.tap();
  await expect(page).toHaveURL(/\/game\/[0-9a-f]+$/);
});

test('short landscape chat marks incoming messages until opened', interaction, async ({ page, browser, baseURL }) => {
  const { createLobby } = await graphql(page,
    'mutation { createLobby(name: "commander", lobbyName: "chat patrol") { id } }');
  const id = JSON.stringify(createLobby.id);
  await page.goto(`/lobby/${createLobby.id}`);
  const chatTab = page.getByRole('tab', { name: /^chat/ });
  await expect(chatTab).toHaveAccessibleName('chat');

  const peer = await browser.newContext({ baseURL });
  try {
    const peerPage = await peer.newPage();
    await graphql(peerPage, `{ lobby(id: ${id}) { id } }`);
    await graphql(peerPage, `mutation { joinLobby(id: ${id}, name: "scout") { id } }`);
    await graphql(peerPage, `mutation {
      sendChat(input: { id: ${id}, messageId: "landscape-chat-1", text: "ready to play" }) { sequence }
    }`);
    await expect(chatTab).toHaveAccessibleName('chat, unread messages');
    await expect(chatTab).toHaveText('chat •');
    await chatTab.tap();
    await expect(chatTab).toHaveAccessibleName('chat');
    await expect(page.getByText('scout: ready to play')).toBeInViewport();
  } finally {
    await peer.close();
  }
});

test('battlefield', async ({ page }) => {
  await openGame(page);
  await snapshot(page, 'battlefield');
});

test('orders rail', async ({ page }) => {
  await openGame(page);
  await page.getByRole('button', { name: /tank 11$/ }).click();
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  await expect(orders.getByRole('button', { name: 'move', exact: true })).toBeVisible();
  await expect(orders.locator('[aria-keyshortcuts]')).toHaveCount(0);
  await snapshot(page, 'orders-rail');
  await page.setViewportSize({ width: 667, height: 260 });
  const panel = page.getByRole('complementary', { name: 'selection panel' });
  const scrollArea = panel.locator(':scope > div').filter({ has: orders });
  await swipeUp(page, scrollArea);
  await expect.poll(() => scrollArea.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
});

for (const order of ['move', 'attack move']) {
  test(`touch drag traces and confirms ${order}`, interaction, async ({ page }) => {
    await openGame(page);
    const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
    const tank = battlefield.getByRole('button', { name: /tank 11\b/ });
    const dimmedSprite = tank.locator('..').locator(':scope > g[filter="url(#battlefield-ordered-unit)"]');
    await expect(dimmedSprite).toHaveCount(0);
    await tank.tap();
    const orders = page.getByRole('region', { name: 'unit orders', exact: true });
    await orders.getByRole('button', { name: order, exact: true }).tap();
    const instruction = order === 'attack move'
      ? 'drag a route or tap your square to attack in place.'
      : 'drag to trace a route, or tap a destination.';
    await expect(page.getByText(instruction)).toBeVisible();

    const tile = (x, y) => tilePoint(battlefield, x, y);
    const pinchAnchor = await tile(4, 8);
    // Trace a staircase to exercise the attack move's diagonal advance.
    const points = '72,136 88,136 88,120 104,120';
    const preview = battlefield.locator('polyline[stroke-width="1.5"]');
    const saved = battlefield.locator('polyline[stroke-dasharray="2 1"]');
    const arrows = preview.locator('..').locator(':scope > g > polygon');
    const session = await page.context().newCDPSession(page);
    const touch = (type, touchPoints = []) =>
      session.send('Input.dispatchTouchEvent', { type, touchPoints });

    try {
      const pinch = distance => [-distance, distance].map((offset, id) => ({
        x: pinchAnchor.x + offset, y: pinchAnchor.y, id,
      }));
      const svgWidth = () => battlefield.evaluate(element => parseFloat(getComputedStyle(element).width));
      const initialWidth = await svgWidth();
      await touch('touchStart', pinch(24));
      await touch('touchMove', pinch(48));
      await touch('touchEnd');
      // WebKit must lay out the zoomed SVG at the new width before perspective.
      await expect.poll(svgWidth).toBeGreaterThan(initialWidth * 1.9);
      const bounds = await battlefield.boundingBox();
      const origin = await tile(4, 8);
      expect(Math.abs(origin.x - pinchAnchor.x)).toBeLessThan(1);
      expect(Math.abs(origin.y - pinchAnchor.y)).toBeLessThan(1);

      await touch('touchStart', [origin]);
      await touch('touchMove', [await tile(4, 9)]);
      await expect(preview).toHaveAttribute('points', '72,136 72,152');
      await touch('touchCancel');
      await expect(saved).toHaveCount(0);

      await touch('touchStart', [origin]);
      await touch('touchMove', [await tile(5, 8)]);
      await touch('touchMove', [await tile(5, 7)]);
      await touch('touchMove', [await tile(6, 7)]);
      await expect(preview).toHaveAttribute('points', points);
      if (order === 'attack move') {
        await expect(arrows).toHaveCount(1);
      }
      expect(await battlefield.boundingBox()).toEqual(bounds);
      await touch('touchEnd');
    } finally {
      await session.detach();
    }

    if (order === 'attack move') {
      const facing = battlefield.getByLabel('choose attack move final direction');
      await expect(facing).toBeVisible();
      await expect(preview).toHaveAttribute('points', points);
      await expect(arrows).toHaveCount(1);
      await facing.getByRole('button', { name: 'face north', exact: true }).tap();
    }
    await expect(saved).toHaveAttribute('points', points);
    if (order === 'attack move') {
      const savedArrows = saved.locator('..').locator(':scope > g > polygon');
      await expect(savedArrows).toHaveCount(1);
      await expect(savedArrows.locator('..')).toHaveAttribute('transform', 'translate(104 120) rotate(-90)');
      const diagonalFacing = battlefield.locator('[data-combat-facing="attack move"] > polyline');
      await expect(diagonalFacing).toHaveAttribute('points', '8,0 16,0 16,8');
      await expect(diagonalFacing).toHaveCSS('fill', 'none');
    }
    await expect(dimmedSprite).toHaveCount(1);
    const summary = page.getByRole('heading', { name: order, exact: true });
    await expect(summary).toBeVisible();
    await page.getByRole('button', { name: 'revoke order', exact: true }).tap();
    await expect(summary).toHaveCount(0);
    await expect(saved).toHaveCount(0);
    await expect(dimmedSprite).toHaveCount(0);
    if (order === 'move') {
      await test.step('holding at the selection rail reveals a reachable tile', async () => {
        await checkTouchEdgePan(page, battlefield, orders);
      });
    } else {
      await test.step('tapping the attacker after revoking its route allows any facing in place', async () => {
        await tank.tap();
        await orders.getByRole('button', { name: 'attack move', exact: true }).tap();
        await tank.tap();
        await expect(battlefield.locator('[data-attack-direction]')).toHaveCount(4);
        await battlefield.getByRole('button', { name: 'face west', exact: true }).tap();
        await expect(summary).toBeVisible();
        await expect(saved).toHaveCount(0);
        await expect(battlefield.locator('[data-combat-facing="attack move"] > path'))
          .toHaveAttribute('transform', 'rotate(270 8 8)');
      });
    }
  });
}

async function checkTouchEdgePan(page, battlefield, orders) {
  const navigation = page.getByLabel('battlefield navigation', { exact: true });
  const rail = page.getByRole('complementary', { name: 'selection panel' });
  const previousWidth = (await battlefield.boundingBox()).width;
  await navigation.focus();
  await page.keyboard.press('Home');
  await expect.poll(async () => (await battlefield.boundingBox()).width).toBeLessThan(previousWidth / 1.9);
  const overview = await battlefield.boundingBox();
  await battlefield.getByRole('button', { name: /tank 11\b/ }).tap();
  await orders.getByRole('button', { name: 'move', exact: true }).tap();

  const anchor = { x: (await tilePoint(battlefield, 4, 8)).x, y: page.viewportSize().height / 2 };
  const pinch = distance => [-distance, distance].map((offset, id) => ({
    x: anchor.x + offset, y: anchor.y, id,
  }));
  const railLeft = (await rail.boundingBox()).x;
  const destination = battlefield.getByRole('button', { name: 'move to (8, 8)', exact: true });
  const preview = battlefield.locator('polyline[stroke-width="1.5"]');
  const saved = battlefield.locator('polyline[stroke-dasharray="2 1"]');
  const destinationEndpoint = / 136,136$/;
  const session = await page.context().newCDPSession(page);
  const touch = (type, touchPoints = []) =>
    session.send('Input.dispatchTouchEvent', { type, touchPoints });

  try {
    await touch('touchStart', pinch(18));
    await touch('touchMove', pinch(90));
    await touch('touchEnd');
    await expect.poll(async () => (await battlefield.boundingBox()).width).toBeGreaterThan(overview.width * 4.9);
    const zoomedWidth = (await battlefield.boundingBox()).width;
    expect((await destination.boundingBox()).x).toBeGreaterThan(railLeft);

    // Elm measures animation-frame deltas with Date.now.
    await page.clock.setSystemTime(await page.evaluate(() => Date.now()));
    const origin = await tilePoint(battlefield, 4, 8);
    await touch('touchStart', [origin]);
    await touch('touchMove', [{ x: railLeft - 5, y: origin.y }]);
    // The preview must reach the hidden tile without another touch event.
    await expect.poll(() => preview.getAttribute('points', { timeout: 100 }), {
      intervals: [16, 32, 50],
    }).toMatch(destinationEndpoint);
    await expect.poll(async () => {
      const bounds = await destination.boundingBox();
      return bounds.x + bounds.width / 2;
    }).toBeLessThan(railLeft - 60);

    const revealed = await destination.boundingBox();
    await touch('touchMove', [{ x: revealed.x + revealed.width / 2, y: origin.y }]);
    await expect(preview).toHaveAttribute('points', destinationEndpoint);
    const panAfterMovingInward = await battlefield.evaluate(async element => {
      const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
      await frame();
      const left = element.getBoundingClientRect().left;
      for (let index = 0; index < 4; index++) await frame();
      return element.getBoundingClientRect().left - left;
    });
    expect(panAfterMovingInward).toBe(0);
    expect((await battlefield.boundingBox()).width).toBeCloseTo(zoomedWidth, 2);
    await touch('touchEnd');
    await expect(saved).toHaveAttribute('points', destinationEndpoint);
  } finally {
    await session.detach();
  }
}

async function tilePoint(battlefield, x, y, fraction = 0.5) {
  const tile = await battlefield.locator(`g[transform="translate(${x * 16} ${y * 16})"] > rect[stroke-width="0.25"]`).boundingBox();
  return { x: tile.x + fraction * tile.width, y: tile.y + tile.height / 2 };
}

test('touch follows the visible tiles on a tilted board', interaction, async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const tank = battlefield.getByRole('button', { name: /tank 11$/ });
  await tank.tap();
  const orders = page.getByRole('region', { name: 'unit orders', exact: true });
  await orders.getByRole('button', { name: 'move', exact: true }).tap();

  const session = await page.context().newCDPSession(page);
  const touch = (type, touchPoints = []) =>
    session.send('Input.dispatchTouchEvent', { type, touchPoints });

  try {
    await touch('touchStart', [await tilePoint(battlefield, 4, 8)]);
    await touch('touchMove', [await tilePoint(battlefield, 4, 7)]);
    await touch('touchMove', [await tilePoint(battlefield, 5, 7, 0.96)]);
    await expect(battlefield.locator('polyline[stroke-width="1.5"]')).toHaveAttribute('points', '72,136 72,120 88,120');
    await touch('touchEnd');
  } finally {
    await session.detach();
  }

  await expect(battlefield.locator('polyline[stroke-dasharray="2 1"]')).toHaveAttribute('points', '72,136 72,120 88,120');
});

test('details rail', async ({ page }) => {
  await openMobileDetails(page);
  await snapshot(page, 'details-rail');
  const terrain = page.getByRole('region', { name: 'terrain', exact: true });
  await expect(terrain.getByRole('img')).toHaveCount(0);
  const aboutTerrain = terrain.getByRole('button', { name: /^about terrain:/ });
  await aboutTerrain.tap();
  const dialog = page.getByRole('dialog', { name: /^about terrain:/ });
  const close = dialog.getByRole('button', { name: 'close', exact: true });
  await expect(dialog.getByRole('button')).toHaveCount(1);
  await expect(close).toBeInViewport({ ratio: 1 });
  const bottomGap = await close.evaluate(button =>
    button.closest('dialog').getBoundingClientRect().bottom - button.getBoundingClientRect().bottom
  );
  expect(bottomGap).toBeLessThan(24);
  await close.tap();
  await expect(dialog).toHaveCount(0);
  await expect(aboutTerrain).toBeFocused();
});

test('about unit keeps the title and close button visible while content scrolls', async ({ page }) => {
  await openMobileDetails(page);
  await page.setViewportSize({ width: 667, height: 260 });
  const about = page.getByRole('button', { name: 'about tank', exact: true });
  await about.tap();

  const dialog = page.getByRole('dialog', { name: 'about tank', exact: true });
  const title = dialog.getByText('about tank', { exact: true });
  const close = dialog.getByRole('button', { name: 'close', exact: true });
  await expect(dialog.getByRole('button')).toHaveCount(1);
  await expect(dialog.locator('svg image')).toBeVisible();
  await expect(close).toBeInViewport({ ratio: 1 });
  const titleBounds = await title.boundingBox();
  const closeBounds = await close.boundingBox();
  const rows = dialog.getByRole('table', { name: 'unit statistics' }).getByRole('row');
  await expect(rows.last()).not.toBeInViewport();
  const scrollArea = dialog.getByRole('table').locator('xpath=ancestor::div[3]');
  await swipeUp(page, scrollArea);
  await expect.poll(() => scrollArea.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
  expect(await title.boundingBox()).toEqual(titleBounds);
  expect(await close.boundingBox()).toEqual(closeBounds);

  await close.tap();
  await expect(dialog).toHaveCount(0);
  await expect(about).toBeFocused();
});

test('tap a depot or empty tile to inspect it', async ({ page }) => {
  await openGame(page);
  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const panel = page.getByRole('complementary', { name: 'selection panel' });
  const details = panel.getByRole('tab', { name: 'details', exact: true });
  const depot = battlefield.getByRole('button', { name: /^(supply|fuel) depot$/ }).first();
  const close = panel.getByRole('button', { name: 'close', exact: true });
  await expect(panel).toHaveCount(0);

  await depot.tap();
  await expect(details).toHaveAttribute('aria-selected', 'true');
  const depotDetails = panel.getByRole('region', { name: /^(supply|fuel) depot$/ });
  await expect(depotDetails).toBeVisible();
  await expect(depotDetails.getByRole('img')).toHaveCount(0);
  await close.tap();
  await expect(panel).toHaveCount(0);

  const emptyTile = await battlefield.locator('rect[fill="transparent"][stroke-width="0.25"]').evaluateAll(tiles => {
    for (const tile of tiles) {
      const bounds = tile.getBoundingClientRect();
      const x = bounds.x + bounds.width / 2;
      const y = bounds.y + bounds.height / 2;
      if (document.elementFromPoint(x, y) === tile) return { x, y };
    }
    return null;
  });
  expect(emptyTile, 'an unobstructed terrain tile').not.toBeNull();
  await page.touchscreen.tap(emptyTile.x, emptyTile.y);
  await expect(details).toHaveAttribute('aria-selected', 'true');
  await expect(panel.getByRole('region', { name: 'terrain', exact: true })).toBeVisible();
  await expect(panel.getByRole('tab', { name: 'orders', exact: true })).toHaveCount(0);
  await close.tap();
  await expect(panel).toHaveCount(0);
});

test('settings', async ({ page }) => {
  await openMobileDetails(page);
  await page.getByRole('button', { name: 'menu', exact: true }).click();
  await page.getByRole('button', { name: 'settings', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'settings', exact: true });
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('button', { name: 'close settings', exact: true })).toHaveCount(0);
  await snapshot(page, 'settings');

  await page.setViewportSize({ width: 667, height: 260 });
  const done = dialog.getByRole('button', { name: 'done', exact: true });
  const tabs = dialog.getByRole('tablist');
  await expect(done).toBeInViewport({ ratio: 1 });
  await expect(tabs).toBeInViewport({ ratio: 1 });
  const doneBeforeScroll = await done.boundingBox();
  const tabsBeforeScroll = await tabs.boundingBox();

  for (const name of ['dialogs', 'audio']) {
    await tabs.getByRole('tab', { name, exact: true }).click();
    const pane = dialog.getByRole('tabpanel', { name, exact: true });
    const scrollArea = pane.locator(':scope > div');
    const scrollBounds = await scrollArea.boundingBox();
    expect(scrollBounds.y).toBe(tabsBeforeScroll.y);
    expect(scrollBounds.y + scrollBounds.height).toBe(doneBeforeScroll.y + doneBeforeScroll.height);
    expect(scrollBounds.x).toBeGreaterThan(doneBeforeScroll.x + doneBeforeScroll.width);
    await swipeUp(page, scrollArea);
    await expect.poll(() => scrollArea.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
    expect(await done.boundingBox()).toEqual(doneBeforeScroll);
    expect(await tabs.boundingBox()).toEqual(tabsBeforeScroll);
  }

  await done.click();
  await expect(dialog).toHaveCount(0);
});

test('units without orders scroll above the submission actions', interaction, async ({ page }) => {
  await page.setViewportSize({ width: 667, height: 260 });
  await openGame(page);
  await page.getByRole('button', { name: 'submit turn', exact: true }).tap();

  const dialog = page.getByRole('dialog', { name: 'units without orders', exact: true });
  const units = dialog.getByRole('list', { name: 'units that will hold position' });
  const keepPlanning = dialog.getByRole('button', { name: 'keep planning', exact: true });
  await expect(units.getByRole('listitem')).toHaveText([
    'infantry', 'infantry', 'infantry', 'truck', 'truck', 'tank', 'field gun', 'field gun',
  ]);
  await expect(keepPlanning).toBeInViewport({ ratio: 1 });
  await expect(dialog.getByRole('button', { name: 'submit anyway' })).toBeInViewport({ ratio: 1 });
  await expect(dialog.getByRole('checkbox', { name: 'skip this dialog' })).toBeInViewport({ ratio: 1 });
  const actionsBeforeScroll = await keepPlanning.boundingBox();
  expect(page.viewportSize().height - actionsBeforeScroll.y - actionsBeforeScroll.height).toBeLessThanOrEqual(16);

  await swipeUp(page, units);
  await expect.poll(() => units.evaluate(element => element.scrollTop)).toBeGreaterThan(0);
  expect(await keepPlanning.boundingBox()).toEqual(actionsBeforeScroll);

  await keepPlanning.tap();
  await expect(dialog).toHaveCount(0);
});

test('resolved turn report on a short screen', async ({ page }) => {
  const dialog = await openResolvedTurnReport(page);
  await expectReportFits(page, dialog, { width: 852, height: 393 });
  await expectReportFits(page, dialog, { width: 667, height: 320 });
  await snapshot(page, 'resolved-turn-report');
  await dialog.getByRole('button', { name: 'begin turn', exact: true }).click();
  await expect(dialog).toHaveCount(0);
});

test('resolved turn report with spare height', async ({ page }) => {
  const dialog = await openResolvedTurnReport(page);
  await expectReportFits(page, dialog, { width: 828, height: 379 });
  await snapshot(page, 'resolved-turn-report-roomy');
});

test('game over opens with the result, report, and actions visible in landscape', interaction, async ({ page }) => {
  await openResolvedTurnReport(page);
  const id = JSON.stringify(page.url().split('/').pop());
  await graphql(page, `mutation { resignGame(id: ${id}) { id } }`);
  await page.setViewportSize({ width: 667, height: 260 });
  await page.reload();

  const dialog = page.getByRole('dialog', { name: 'game over', exact: true });
  const result = dialog.getByRole('heading', { name: / wins$/ });
  const report = dialog.getByRole('region', { name: 'previous turn report' });
  const feedback = dialog.getByRole('button', { name: 'give feedback', exact: true });
  const returnButton = dialog.getByRole('button', { name: 'return to battlefield', exact: true });
  await expect(result).toBeFocused();
  await expect(dialog.getByRole('button', { name: 'find another match' })).toHaveCount(0);
  await expect.poll(() => dialog.locator(':scope > div').nth(1).evaluate(body =>
    body.scrollHeight - body.clientHeight
  )).toBeLessThanOrEqual(1);
  await expect(result).toBeInViewport({ ratio: 1 });
  await expect(report).toBeInViewport({ ratio: 1 });
  await expect(feedback).toBeInViewport({ ratio: 1 });
  await expect(returnButton).toBeInViewport({ ratio: 1 });
  expect((await report.boundingBox()).x).toBeLessThan((await returnButton.boundingBox()).x);

  await feedback.tap();
  const feedbackDialog = page.getByRole('dialog', { name: 'feedback', exact: true });
  await feedbackDialog.getByRole('button', { name: 'close', exact: true }).tap();
  await expect(feedback).toBeFocused();
  await returnButton.tap();
  await expect(dialog).toHaveCount(0);
});

async function startFactoryGame(page, request, mapType = 'visual-factory') {
  const { createLobby } = await graphql(page,
    'mutation { createLobby(name: "commander", lobbyName: "production") { id } }');
  const id = JSON.stringify(createLobby.id);
  await graphql(page, `mutation { setLobbyMap(id: ${id}, mapType: ${JSON.stringify(mapType)}) { id } }`);
  await graphql(page, `mutation { setLobbySide(id: ${id}, playerNumber: PLAYER1) { id } }`);
  const peer = { request };
  await graphql(peer, `{ lobby(id: ${id}) { id } }`);
  await graphql(peer, `mutation { joinLobby(id: ${id}, name: "peer") { id } }`);
  await graphql(page, `mutation { startGame(id: ${id}) { id } }`);
  // Playback needs an advancing clock between turn submissions.
  await page.clock.install();
  const peerSubmit = number => graphql(peer,
    `mutation { submitTurn(id: ${id}, turnNumber: ${number}, orders: []) { turnNumber } }`);
  const prepare = async (turn, purchases, deployments = []) => {
    // Both players submit from the same address, which replenishes two
    // submissions a second across all the factory games on this server.
    if (turn > 1) await delay(1000);
    await graphql(page, `mutation ($plan: FactoryOrdersInput!) {
      submitTurn(id: ${id}, turnNumber: ${turn}, orders: [], factoryOrders: $plan) { submitted }
    }`, { plan: { purchases, deployments } });
    await peerSubmit(turn);
  };
  return { id, peerSubmit, prepare, url: `/game/${createLobby.id}` };
}

test('first-game briefing shows the available supply routes and one tip at a time', factorySession, async ({ page, request }) => {
  const { url } = await startFactoryGame(page, request);
  await page.setViewportSize({ width: 667, height: 320 });
  const briefing = await openBriefing(page, url);
  const factory = briefing.getByRole('button', { name: /use your factory/ });
  const refinery = briefing.getByRole('button', { name: /refineries make fuel/ });
  const exhaustion = briefing.getByRole('button', { name: /exhausted unit/i });
  const dismiss = briefing.getByRole('button', { name: /got it/ });
  await expect(briefing).toContainText('buy a truck');
  await expect(briefing).toContainText('either team can use supply depots');
  await expect(briefing).not.toContainText('fuel depot');
  await expect(factory).toBeInViewport({ ratio: 1 });
  await expect(briefing.getByRole('button', { name: 'unload cargo' })).toBeInViewport({ ratio: 1 });
  await expect(dismiss).toBeInViewport({ ratio: 1 });

  await factory.tap();
  await expect(factory).toHaveAttribute('aria-expanded', 'true');
  await expect(briefing.getByText(/each city earns \$512 per turn/)).toBeVisible();
  await refinery.tap();
  await expect(factory).toHaveAttribute('aria-expanded', 'false');
  await expect(briefing.getByText(/each city earns/)).toBeHidden();
  await expect(briefing.getByText(/your 3 refineries/)).toBeVisible();
  await refinery.tap();
  await expect(refinery).toHaveAttribute('aria-expanded', 'false');

  const depots = briefing.getByRole('button', { name: 'shared depots' });
  await depots.tap();
  await expect(depots).toHaveAttribute('aria-expanded', 'true');
  await page.keyboard.press('Escape');
  await expect(depots).toBeFocused();
  await expect(depots).toHaveAttribute('aria-expanded', 'false');

  await exhaustion.tap();
  await expect(briefing.getByText(/two full turns/)).toBeInViewport({ ratio: 1 });
  await expect(dismiss).toBeInViewport({ ratio: 1 });
  await page.keyboard.press('Escape');
  await expect(exhaustion).toHaveAttribute('aria-expanded', 'false');
  await expect(exhaustion).toBeFocused();
  await expect(briefing).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.locator('#turn-introduction')).toBeVisible();
  await page.reload();
  await expect(page.locator('#turn-introduction')).toBeVisible();
  await expect(briefing).toHaveCount(0);
});

test('first-game briefing omits unavailable depots and refineries', factorySession, async ({ page, request }) => {
  const { url } = await startFactoryGame(page, request, 'factory-discovery');
  const briefing = await openBriefing(page, url);
  await expect(briefing).not.toContainText(/depot|refiner|buy a truck/);
});

test('turn-one factory outlines pause for orders and clear when any factory opens', factorySession, async ({ page, request }) => {
  const { url } = await startFactoryGame(page, request, 'factory-discovery');
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const outlines = board.locator('[data-factory-discovery]');
  const animation = outlines.first().locator('../..');
  const infantry = board.getByRole('button', { name: /^player 1 infantry/ });
  const picker = page.getByRole('dialog', { name: 'select', exact: true });
  const factory = page.getByRole('dialog', { name: 'factory', exact: true });

  await expect(board.getByRole('button', { name: /^player 2 factory/ })).toBeVisible();
  await expect(outlines).toHaveCount(2);
  const positions = await outlines.locator('..').evaluateAll(tiles =>
    tiles.map(tile => tile.getAttribute('transform')).sort());
  expect(positions).toEqual(['translate(16 48)', 'translate(32 32)']);
  await expect(animation).toHaveCSS('animation-name', 'none');
  await expect(animation).toHaveCSS('opacity', '1');
  await expect(animation).toHaveCSS('pointer-events', 'none');
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await expect(animation).toHaveCSS('animation-name', 'fightlines-factory-discovery');
  const blinkOpacity = await animation.evaluate(async element => {
    const [blink] = element.getAnimations();
    blink.pause();
    await blink.ready;
    const opacity = [0, 1080, 1680, 2100, 2400].map(milliseconds => {
      blink.currentTime = milliseconds;
      return getComputedStyle(element).opacity;
    });
    blink.play();
    return opacity;
  });
  expect(blinkOpacity).toEqual(['1', '0.5', '0', '0.5', '1']);

  await infantry.tap();
  await picker.getByRole('button', { name: 'infantry', exact: true }).tap();
  await page.getByRole('button', { name: 'move', exact: true }).tap();
  await expect(board.getByRole('button', { name: 'move to (3, 2)', exact: true })).toBeVisible();
  await expect(outlines).toHaveCount(0);
  await page.keyboard.press('Escape');
  await expect(outlines).toHaveCount(2);

  await page.keyboard.press('Escape');
  await infantry.press('Enter');
  await picker.getByRole('button', { name: 'factory', exact: true }).tap();
  await expect(factory).toBeVisible();
  await factory.getByRole('button', { name: 'done', exact: true }).tap();
  await expect(outlines).toHaveCount(0);

  await page.reload();
  await expect(board).toBeVisible();
  await expect(outlines).toHaveCount(0);
});

test('factory outlines expire after turn one even when skipped', factorySession, async ({ page, request }) => {
  const { peerSubmit, url } = await startFactoryGame(page, request);
  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const outlines = board.locator('[data-factory-discovery]');
  const turn = page.getByRole('region', { name: 'game header' }).getByRole('status');
  const submit = page.getByRole('button', { name: 'submit turn', exact: true });

  await page.goto(url);
  await expect(outlines).toHaveCount(1);
  await submit.tap();
  await expect(page.getByRole('button', { name: 'turn submitted', exact: true })).toBeVisible();
  await expect(outlines).toHaveCount(0);
  await peerSubmit(1);
  await expect(turn).toHaveText('turn 2');
  await expect(submit).toBeEnabled();
  await expect(outlines).toHaveCount(0);
});

async function expectTruckFuel(page, id, { tank, drum }) {
  const { game } = await graphql(page, `{ game(id: ${id}) {
    scenario { units { resources { fuel { current } supplyCargo { kind current } } } }
  } }`);
  expect(game.scenario.units[0].resources).toEqual({
    fuel: { current: tank }, supplyCargo: [{ kind: 'FUEL', current: drum }],
  });
}

test('the factory previews the next truck’s starting fuel before deployment', factorySession, async ({ page, request }) => {
  const { prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, []);
  await prepare(2, [{ factory, product: 'TRUCK' }, { factory, product: 'TRUCK' }]);
  await prepare(3, []);
  await page.setViewportSize({ width: 667, height: 320 });
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const building = board.getByRole('button', { name: /^player 1 factory/ });
  const dialog = page.getByRole('dialog', { name: 'factory', exact: true });
  const picker = page.getByRole('dialog', { name: 'load fuel drums' });
  const deploy = dialog.getByRole('button', { name: 'deploy truck', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });
  const full = dialog.getByText('starting fuel 256/256', { exact: true });
  const warning = "can deploy, but can't move until refueled";
  const startTruckAtRefinery = async () => {
    await deploy.first().tap();
    await board.locator('#building-battlefield-tile-1-3').tap();
    await button('hold position').tap();
    await expect(picker.getByText('refinery · 192 fuel available')).toBeVisible();
  };

  await building.tap();
  await expect(full).toHaveCount(2);
  await expect(dialog.getByText(warning)).toHaveCount(0);
  await startTruckAtRefinery();
  await button('proceed without loading').tap();
  await building.tap();
  await expect(deploy).toHaveAccessibleDescription('starting fuel 192/256');
  await expect(dialog.getByText(warning)).toHaveCount(0);

  await button('revoke truck deployment').tap();
  await expect(full).toHaveCount(2);
  await startTruckAtRefinery();
  await picker.getByRole('checkbox', { name: /192 \/ 1024 fuel/ }).tap();
  await button('load cargo').tap();
  await building.tap();
  await expect(deploy).toHaveAccessibleDescription(`starting fuel 0/256 ${warning}`);
  await expect(dialog.getByText(warning)).toBeInViewport({ ratio: 1 });
  await expect(deploy).toBeEnabled();
  await deploy.tap();
  await button('deploy at (3, 3)').tap();
  await expect(button('move')).toBeDisabled();
  await expect(button('hold position')).toBeEnabled();
});

test('a refinery badge and truck pickup use only the fuel stored there', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await page.goto(url);
  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const stock = amount => board.getByRole('button', { name: `player 1 refinery · ${amount} / 4096` });
  const badge = amount => stock(amount).locator('..').locator('[data-refinery-fuel]');
  const button = name => page.getByRole('button', { name, exact: true });
  const red = 'rgb(242, 29, 35)';
  const yellow = 'rgb(227, 211, 75)';
  const green = 'rgb(75, 191, 99)';
  const expectColor = (amount, color) => expect(badge(amount).first().locator('text')).toHaveCSS('fill', color);
  await expect(badge(256)).toHaveText(['256', '256', '256']);
  await expectColor(256, yellow);
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  // Four turns bring each refinery from 256 fuel to 512.
  for (let turn = 2; turn <= 4; turn++) await prepare(turn, []);
  await page.reload();
  await expect(badge(512)).toHaveText(['512', '512', '512']);
  await board.getByRole('button', { name: /^player 1 factory/ }).tap();
  await expect(page.getByLabel('available fuel')).toHaveText('512');
  await button('deploy truck').tap();
  await board.locator('#building-battlefield-tile-1-3').tap();
  await expect(button('move')).toBeEnabled();
  await expect(button('move')).toBeFocused();
  await button('hold position').tap();
  const picker = page.getByRole('dialog', { name: 'load fuel drums' });
  await expect(picker.getByText('refinery · 256 fuel available')).toBeVisible();
  await expect(picker.getByRole('checkbox')).toHaveCount(1);
  await expect(button('load cargo')).toBeDisabled();
  await picker.getByRole('button', { name: 'proceed without loading' }).tap();
  await expect(picker).toHaveCount(0);
  await expect(badge(256)).toHaveText('256');
  await expect(badge(512)).toHaveText(['512', '512']);
  await stock(256).tap();
  const fuel = page.getByRole('meter', { name: 'player 1 refinery fuel' });
  await expect(fuel).toHaveAttribute('aria-valuenow', '256');
  await page.getByRole('complementary', { name: 'selection panel' })
    .getByRole('button', { name: 'close', exact: true }).tap();
  await peerSubmit(5);
  await button('submit turn').tap();

  // The first refinery supplies 256 fuel, then all three produce 64 fuel.
  await expect(badge(320)).toHaveText('320');
  await expect(badge(576)).toHaveText(['576', '576']);
  await expect(board.locator('[data-refinery-fuel]')).toHaveCount(3);
  await expect(board.getByRole('button', { name: /player 2 refinery ·/ })).toHaveCount(0);
  await expectColor(320, yellow);
  await expectColor(576, yellow);

  const tile = await board.locator('#building-battlefield-tile-1-3').boundingBox();
  const marker = await badge(320).boundingBox();
  const leftGap = marker.x - tile.x;
  const bottomGap = tile.y + tile.height - marker.y - marker.height;
  expect(leftGap).toBeGreaterThanOrEqual(0);
  expect(leftGap).toBeLessThan(tile.width * 0.1);
  expect(bottomGap).toBeGreaterThanOrEqual(0);
  expect(bottomGap).toBeLessThan(tile.height * 0.1);
  expect(Math.abs(marker.width - marker.height)).toBeLessThan(tile.width * 0.1);

  const blinking = badge(320).locator('..');
  await expect(blinking).toHaveCSS('animation-name', 'none');
  await expect(blinking).toHaveCSS('opacity', '1');
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await expect(board).toHaveCSS('animation-duration', '2s');
  // A badge mounted during the hidden half must join the board immediately.
  const newOpacity = await board.evaluate(element => {
    const clock = element.getAnimations().find(a => a.animationName === 'fightlines-badge-blink');
    clock.pause();
    clock.currentTime = 1500;
    const badge = element.querySelector('[data-refinery-fuel]').parentElement;
    const copy = badge.cloneNode(true);
    badge.after(copy);
    const opacity = getComputedStyle(copy).opacity;
    copy.remove();
    return opacity;
  });
  expect(newOpacity).toBe('0');
  await expect(blinking).toHaveCSS('opacity', '0');
  await stock(320).tap();
  await page.emulateMedia({ reducedMotion: 'reduce' });
  const panel = page.getByRole('complementary', { name: 'selection panel' });
  const hp = panel.getByRole('meter', { name: 'player 1 refinery hp' });
  await expect(hp).toHaveAttribute('aria-valuenow', '2');
  await expect(hp).toHaveAttribute('aria-valuemax', '2');
  const gauge = panel.getByRole('meter', { name: 'player 1 refinery fuel' });
  await expect(gauge).toHaveAttribute('aria-valuenow', '320');
  await expect(gauge).toHaveAttribute('aria-valuemax', '4096');
  await expect(gauge.locator('div')).toHaveCSS('background-color', yellow);
  await expect(panel.getByText('low', { exact: true })).toHaveCount(0);
  await panel.getByRole('button', { name: 'about player 1 refinery fuel' }).tap();
  const help = page.getByRole('dialog', { name: 'about player 1 refinery' });
  await expect(help).toContainText('produces 64 fuel');
  await expect(help).toContainText('one square away, even diagonally');
  await help.getByRole('button', { name: 'close', exact: true }).tap();
  await panel.getByRole('button', { name: 'close', exact: true }).tap();

  await board.getByRole('button', { name: /^player 1 truck / }).tap();
  await expect(button('move')).toBeEnabled();
  await button('hold position').tap();
  await expect(picker.getByText('refinery · 320 fuel available')).toBeVisible();
  await picker.getByRole('checkbox', { name: /320 \/ 1024 fuel/ }).tap();
  await button('load cargo').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await peerSubmit(6);
  await expect(badge(640)).toHaveText(['640', '640']);
  await expect(badge(64)).toHaveText('64');
  const freightBadge = board.locator('[data-unit-freight]');
  await expect(freightBadge).toBeVisible();
  const freight = await freightBadge.boundingBox();
  const counter = await badge(64).boundingBox();
  expect(counter.x + counter.width).toBeLessThanOrEqual(freight.x);
  await expectTruckFuel(page, id, { tank: 256, drum: 320 });

  // Exercise the remaining cutoffs without playing out turns of production.
  await page.route('**/graphql', async route => {
    if (!/\bgameEntry\s*\(/.test(route.request().postDataJSON()?.query ?? '')) return route.continue();
    const response = await route.fetch();
    const json = await response.json();
    const { buildings } = json.data.gameEntry.snapshot.scenario;
    const refineries = buildings.filter(building => building.stock);
    for (const [index, fuel] of [255, 1024, 1025].entries()) {
      refineries[index].stock.current = fuel;
    }
    await route.fulfill({ response, json });
  });
  await page.reload();
  await expectColor(255, red);
  await expectColor(1024, yellow);
  await expectColor(1025, green);
});

test('a truck deploying onto a refinery loads a drum on its first turn', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  await prepare(1, [{ factory: { x: 2, y: 3 }, product: 'TRUCK' }]);
  // Five turns leave 320 fuel for a drum after filling the truck.
  for (let turn = 2; turn <= 5; turn++) await prepare(turn, []);
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });
  await board.getByRole('button', { name: /^player 1 factory/ }).click();
  const picker = page.getByRole('dialog', { name: 'load fuel drums' });
  const truck = board.getByRole('button', { name: /^player 1 truck / });
  const counter = board.locator('g[transform="translate(16 48)"] [data-refinery-fuel]');
  const selectDrum = async () => {
    await button('deploy truck').click();
    await board.locator('#building-battlefield-tile-1-3').click();
    await expect(button('move (m)')).toBeFocused();
    await page.keyboard.press('h');
    await expect(picker.getByText('refinery · 320 fuel available')).toBeVisible();
    await expect(button('load cargo')).toBeDisabled();
    await picker.getByRole('checkbox', { name: /320 \/ 1024 fuel/ }).click();
  };
  await selectDrum();
  await page.keyboard.press('Escape');
  await expect(picker).toHaveCount(0);
  await expect(counter).toHaveText('320');
  await truck.click();
  await expect(page.getByRole('heading', { name: 'deploy', exact: true })).toBeVisible();
  await button('revoke order').click();
  await expect(counter).toHaveText('576');
  await expect(page.getByLabel('available fuel')).toHaveText('576');

  await selectDrum();
  await button('load cargo').click();
  await expect(counter).toHaveText('0');
  const loadOrder = page.getByRole('heading', { name: 'deploy and load fuel drums' });
  await truck.click();
  await expect(loadOrder).toBeVisible();
  await expect(button('revoke order')).toBeVisible();
  await button('submit turn').click();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(button('turn submitted')).toBeVisible();
  await expect(counter).toHaveText('0');
  await truck.click();
  await expect(loadOrder).toBeVisible();
  await expect(button('revoke order')).toHaveCount(0);
  const { game: submitted } = await graphql(page, `{ game(id: ${id}) {
    factory { submitted { deployments { destination { x y } loadCrates refineryFuel } } }
  } }`);
  expect(submitted.factory.submitted.deployments).toEqual([
    { destination: { x: 1, y: 3 }, loadCrates: 1, refineryFuel: 320 },
  ]);

  await peerSubmit(6);
  // Deployment filled the truck. The entire drum remains in its cargo.
  await expect(board.locator('[data-unit-freight]')).toBeVisible();
  await expect(button('player 1 refinery · 64 / 4096')).toBeVisible();
  await expectTruckFuel(page, id, { tank: 256, drum: 320 });
});

test('a newly deployed truck can move to another refinery and load a drum', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  await prepare(1, [{ factory: { x: 2, y: 3 }, product: 'TRUCK' }]);
  for (let turn = 2; turn <= 5; turn++) await prepare(turn, []);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factory = board.getByRole('button', { name: /^player 1 factory/ });
  const button = name => page.getByRole('button', { name, exact: true });
  const picker = page.getByRole('dialog', { name: 'load fuel drums' });
  const route = board.locator('polyline[stroke-dasharray="2 1"]');
  const driveToRefinery = async () => {
    await button('deploy truck').tap();
    await board.locator('#building-battlefield-tile-1-3').tap();
    await button('move').tap();
    await board.locator('#building-battlefield-tile-0-3').tap();
    // The exit refinery has 320 left, but the destination still has all 576.
    await expect(picker.getByText('refinery · 576 fuel available')).toBeVisible();
  };
  await factory.tap();
  await driveToRefinery();
  await button('proceed without loading').tap();
  await expect(route).toHaveAttribute('points', '24,56 8,56');
  await factory.tap();
  await button('revoke truck deployment').tap();

  await driveToRefinery();
  await picker.getByRole('checkbox', { name: /576 \/ 1024 fuel/ }).tap();
  await button('load cargo').tap();
  await factory.tap();
  await expect(page.getByLabel('available fuel')).toHaveText('320');
  await button('done').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(button('turn submitted')).toBeVisible();
  await expect(route).toHaveAttribute('points', '24,56 8,56');
  const { game } = await graphql(page, `{ game(id: ${id}) {
    factory { submitted { deployments { destination { x y } path { x y } loadCrates refineryFuel } } }
  } }`);
  const exit = { x: 1, y: 3 };
  expect(game.factory.submitted.deployments).toEqual([
    { destination: exit, path: [exit, { x: 0, y: 3 }], loadCrates: 1, refineryFuel: 576 },
  ]);

  await peerSubmit(6);
  await expect(board.locator('[data-unit-freight]')).toBeVisible();
  await expect(button('player 1 refinery · 64 / 4096')).toBeVisible();
  // The new drum replaces the eight fuel spent moving one plain tile.
  await expectTruckFuel(page, id, { tank: 256, drum: 568 });
});

test('a tank moves from the far factory exit on its deployment turn', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  // Wait for enough fuel to fill the tank and leave 256 in the refinery.
  for (let turn = 1; turn <= 6; turn++) await prepare(turn, []);
  await prepare(7, [{ factory: { x: 2, y: 3 }, product: 'TANK' }]);
  await prepare(8, []);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factory = board.getByRole('button', { name: /^player 1 factory/ });
  const button = name => page.getByRole('button', { name, exact: true });
  const route = board.locator('polyline[stroke-dasharray="2 1"]');
  await factory.tap();
  await expect(button('deploy tank')).toHaveAccessibleDescription('starting fuel 512/512');
  await button('deploy tank').tap();
  // The refinery is west of the factory. Deploy to the east and keep going.
  await button('deploy at (3, 3)').tap();
  await button('move').tap();
  await button('move to (4, 3)').tap();
  await expect(route).toHaveAttribute('points', '56,56 72,56');
  await factory.tap();
  await expect(page.getByLabel('available fuel')).toHaveText('256');
  await button('done').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(button('turn submitted')).toBeVisible();
  await expect(route).toHaveAttribute('points', '56,56 72,56');

  await peerSubmit(9);
  await expect(button('player 1 refinery · 320 / 4096')).toBeVisible();
  const { game } = await graphql(page, `{ game(id: ${id}) {
    scenario { units { location { ... on OnMap { position { x y } } } resources { fuel { current } } } }
  } }`);
  // One plain tile costs 21 fuel. The factory no longer refills the tank at turn end.
  expect(game.scenario.units).toEqual([{
    location: { position: { x: 4, y: 3 } },
    resources: { fuel: { current: 491 } },
  }]);
});

test('tapping refinery stock chooses the attack move facing before inspecting fuel', factorySession, async ({ page, request }) => {
  const { id, prepare, url } = await startFactoryGame(page, request);
  const start = { x: 2, y: 2 };
  const destination = { x: 1, y: 2 };
  await prepare(1, [{ factory: { x: 2, y: 3 }, product: 'INFANTRY' }]);
  await prepare(2, []);
  const { game } = await graphql(page, `{ game(id: ${id}) { factory { units { id } } } }`);
  const unitId = game.factory.units[0].id;
  await prepare(3, [], [{ unitId, destination: start }]);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });
  await board.getByRole('button', { name: `player 1 infantry ${unitId}` }).tap();
  await button('attack move').tap();
  await button('attack move to (1, 2)').tap();
  await expect(button('face south')).toBeVisible();

  // Hit the counter at (1, 3) with a real touch at its center.
  const counter = board.locator('g[transform="translate(16 48)"] [data-refinery-fuel]');
  await expect(counter).toBeVisible();
  await expect(board.getByRole('button', { name: /^player 1 refinery ·/ })).toHaveCount(0);
  const box = await counter.boundingBox();
  const tapCounter = () => page.touchscreen.tap(box.x + box.width / 2, box.y + box.height / 2);
  await tapCounter();
  await expect(button('revoke order')).toBeVisible();
  await tapCounter();
  await expect(page.getByRole('meter', { name: 'player 1 refinery fuel' })).toBeVisible();

  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  const { game: submitted } = await graphql(page, `{ game(id: ${id}) {
    acceptedUnitOrders { unitId kind direction path { x y } }
  } }`);
  expect(submitted.acceptedUnitOrders).toEqual([
    { unitId, kind: 'ATTACK_MOVE', direction: 'SOUTH', path: [start, destination] },
  ]);
});

test('the factory badge tracks the last available unit during planning', factorySession, async ({ page, request }) => {
  const { prepare, url } = await startFactoryGame(page, request);
  const infantry = { factory: { x: 2, y: 3 }, product: 'INFANTRY' };
  await prepare(1, [infantry, infantry]);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factory = board.getByRole('button', { name: /^player 1 factory/ });
  const badge = board.locator('[data-factory-ready]');
  const button = name => page.getByRole('button', { name, exact: true });
  await expect(factory).toHaveAccessibleName('player 1 factory');
  await expect(badge).toHaveCount(0);
  await prepare(2, []);
  await page.reload();
  await expect(factory).toHaveAccessibleName('player 1 factory, deployment available');
  await expect(badge).toHaveCount(1);
  const tile = await factory.boundingBox();
  const marker = await badge.boundingBox();
  const inset = tile.width * 0.08;
  expect(marker.y - tile.y).toBeGreaterThanOrEqual(0);
  expect(marker.y - tile.y).toBeLessThan(inset);
  const rightGap = tile.x + tile.width - marker.x - marker.width;
  expect(rightGap).toBeGreaterThanOrEqual(0);
  expect(rightGap).toBeLessThan(inset);
  await expect(badge.locator('..')).toHaveCSS('animation-name', 'none');
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await expect(board).toHaveCSS('animation-duration', '2s');
  await expect(badge.locator('..')).toHaveCSS('opacity', '0');

  const deploy = async square => {
    await factory.tap();
    await button('deploy infantry').first().tap();
    await board.getByRole('button', { name: square }).tap();
    await button('hold position').tap();
  };
  await deploy(/at \(3, 3\)$/);
  await expect(badge).toHaveCount(1);
  await deploy(/at \(2, 4\)$/);
  await expect(badge).toHaveCount(0);
  await expect(factory).toHaveAccessibleName('player 1 factory');
  await factory.tap();
  await button('revoke infantry deployment').first().tap();
  await button('done').tap();
  await expect(badge).toHaveCount(1);
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await expect(badge).toHaveCount(0);
});

test('ready infantry deploy directly into a truck parked beside the factory', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  const parking = { x: 3, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'INFANTRY' }]);
  const { game: production } = await graphql(page, `{ game(id: ${id}) { factory { units { id kind } } } }`);
  const truck = production.factory.units.find(unit => unit.kind === 'TRUCK');
  const infantry = production.factory.units.find(unit => unit.kind === 'INFANTRY');
  await prepare(3, [], [{ unitId: truck.id, destination: parking }]);

  await page.goto(url);
  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  // The truck draws 256 of 384 fuel at deployment. The refinery then produces 64.
  await expect(board.getByRole('button', { name: 'player 1 refinery · 192 / 4096' })).toBeVisible();
  const button = name => page.getByRole('button', { name, exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  const storage = page.getByRole('region', { name: 'storage', exact: true });
  const badge = board.locator('[data-factory-ready]');
  const truckButton = button(`player 1 truck ${truck.id}`);

  await test.step('revoking a factory pickup frees the infantry for deployment', async () => {
    await expect(badge).toHaveCount(1);
    await truckButton.tap();
    await button('move').tap();
    await factoryButton.tap();
    await page.getByRole('checkbox', { name: 'infantry, ready to board' }).tap();
    await button('load cargo').tap();
    await expect(badge).toHaveCount(0);
    await factoryButton.tap();
    await expect(button('deploy infantry')).toBeDisabled();
    await expect(storage).toContainText('loading onto truck');
    await button('done').tap();
    await truckButton.tap();
    await button('revoke order').tap();
    await expect(badge).toHaveCount(1);
  });

  await factoryButton.tap();
  await button('deploy infantry').tap();
  await truckButton.tap();
  const loaded = board.getByRole('button', { name: /truck .*passengers: 1/ });
  await expect(loaded).toBeVisible();
  await expect(badge).toHaveCount(0);
  await factoryButton.tap();
  await expect(storage).toContainText('truck on east square planned');
  await button('done').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(loaded).toBeVisible();
  await peerSubmit(4);
  const { game } = await graphql(page, `{ game(id: ${id}) {
    turnNumber scenario { units { id location { ... on Aboard { carrierId } ... on OnMap { position { x y } } } } }
  } }`);
  expect(game.turnNumber).toBe(5);
  expect(game.scenario.units).toEqual(expect.arrayContaining([
    { id: truck.id, location: { position: parking } },
    { id: infantry.id, location: { carrierId: truck.id } },
  ]));
});

async function expectTruckCarryingCrate(page, id) {
  const { game: resolved } = await graphql(page, `{ game(id: ${id}) { scenario {
    units { location { ... on OnMap { position { x y } } } resources { supplyCargo { kind } } }
    supplyCrates { position { x y } }
  } } }`);
  expect(resolved.scenario.supplyCrates).toEqual([]);
  expect(resolved.scenario.units).toEqual([{
    location: { position: { x: 4, y: 3 } }, resources: { supplyCargo: [{ kind: 'SUPPLY' }] },
  }]);
}

test('an occupied factory offers the unit and factory without interrupting orders', factorySession, async ({ page, request }) => {
  const { id, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'SUPPLY_CRATE' }]);
  const { game } = await graphql(page, `{ game(id: ${id}) { factory { units { id } } } }`);
  await prepare(3, [], [{ unitId: game.factory.units[0].id, destination: factory }]);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const truck = board.getByRole('button', { name: /^player 1 truck / });
  const picker = page.getByRole('dialog', { name: 'select', exact: true });
  const occupant = picker.getByRole('button', { name: 'truck', exact: true });
  const building = picker.getByRole('button', { name: 'factory', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });

  await truck.tap();
  await expect(occupant).toHaveAccessibleDescription('give orders');
  await expect(building).toHaveAccessibleDescription('1 ready to deploy');
  await page.setViewportSize({ width: 393, height: 852 });
  await expect(page.getByRole('dialog', { name: 'rotate your phone' })).toBeVisible();
  await page.setViewportSize({ width: 568, height: 260 });
  await expect(occupant).toBeInViewport({ ratio: 1 });
  await expect(building).toBeInViewport({ ratio: 1 });
  await page.keyboard.press('Escape');
  await expect(truck).toBeFocused();

  await truck.press('Enter');
  await building.tap();
  await button('deploy supply crate').tap();
  await board.locator('#battlefield-tile-3-3').tap();
  await expect(picker).toHaveCount(0);
  await truck.tap();
  await expect(building).toHaveAccessibleDescription('open factory');
  await occupant.tap();
  await expect(button('move')).toBeFocused();
  await button('move').tap();
  await button('move to (2, 4)').tap();
  await expect(button('revoke order')).toBeVisible();
  await truck.tap();
  await truck.tap();
  await expect(occupant).toHaveAccessibleDescription('inspect unit');
  await occupant.tap();
  await expect(button('revoke order')).toBeVisible();
});

test('a factory crate loads onto a truck before it drives away', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, []);
  const { game } = await graphql(page, `{ game(id: ${id}) { factory { units { id } } } }`);
  await prepare(3, [], [{ unitId: game.factory.units[0].id, destination: { x: 3, y: 3 } }]);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  const truck = board.getByRole('button', { name: /^player 1 truck / });
  const place = async () => {
    await button('deploy supply crate').tap();
    await truck.tap();
    await expect(truck).toHaveAccessibleName(/freight: 1/);
    await expect(board.locator('[data-freight-unload="supply"]')).toHaveCount(0);
  };
  await test.step('a pickup reserves a newly purchased crate until revoked', async () => {
    await factoryButton.tap();
    await button('buy supply crate for $64').tap();
    await button('done').tap();
    await truck.tap();
    await button('move').tap();
    await factoryButton.tap();
    await page.getByRole('checkbox', { name: /supply crate/ }).tap();
    await button('load cargo').tap();
    await factoryButton.tap();
    await expect(button('deploy supply crate')).toBeDisabled();
    await expect(button('refund supply crate purchase')).toHaveCount(0);
    await button('done').tap();
    await truck.tap();
    await button('revoke order').tap();
  });
  await factoryButton.tap();
  await expect(button('refund supply crate purchase')).toBeEnabled();
  await place();
  await factoryButton.tap();
  await expect(page.getByRole('region', { name: 'storage' })).toContainText('truck on east square planned');
  await button('revoke supply crate deployment').tap();
  await expect(board.locator('[data-unit-freight]')).toHaveCount(0);
  await place();
  await truck.tap();
  await button('move').tap();
  await button('move to (4, 3)').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(truck).toHaveAccessibleName(/freight: 1/);
  await peerSubmit(4);
  await expectTruckCarryingCrate(page, id);
});

test('a truck can load factory cargo before choosing its exit and moving', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'INFANTRY' }]);
  await prepare(3, [{ factory, product: 'SUPPLY_CRATE' }]);
  for (let turn = 4; turn <= 6; turn++) await prepare(turn, []);
  await prepare(7, [{ factory, product: 'FIELD_GUN' }]);
  await prepare(8, []);
  const { game: production } = await graphql(page, `{ game(id: ${id}) { factory { units { id kind } } } }`);
  const truck = production.factory.units.find(unit => unit.kind === 'TRUCK');
  const gun = production.factory.units.find(unit => unit.kind === 'FIELD_GUN');
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  const button = name => page.getByRole('button', { name, exact: true });
  const picker = page.getByRole('dialog', { name: 'load & deploy truck' });
  const cargo = name => picker.getByRole('checkbox', { name });
  const preview = board.getByRole('button', { name: /^player 1 truck / });
  const panel = page.getByRole('region', { name: /^player 1 truck / });
  const carried = panel.getByRole('list', { name: 'carried cargo' });
  const expectLoad = async (passenger, freight) => {
    await expect(preview).toHaveAccessibleName(/cargo: 2 \/ 2, passengers: 1, freight: 1/);
    await expect(panel.getByText('2 / 2 slots')).toBeVisible();
    await expect(carried.getByText(passenger, { exact: true })).toBeVisible();
    await expect(carried.getByText(freight, { exact: true })).toBeVisible();
    await expect(carried.getByRole('button')).toHaveCount(0);
  };
  const expectDeploymentFooter = async () => {
    const back = await button('back to factory').boundingBox();
    const choose = await button('choose deployment square').boundingBox();
    const footer = await button('back to factory').evaluate(button => ({
      left: button.parentElement.getBoundingClientRect().left,
      gap: parseFloat(getComputedStyle(button.parentElement).columnGap),
    }));
    expect(back.x).toBeCloseTo(footer.left);
    expect(choose.y).toBe(back.y);
    expect(choose.x - back.x - back.width).toBeCloseTo(footer.gap, 1);
  };
  const expectCompactTruck = async () => {
    const load = button('load truck');
    const deploy = button('deploy truck');
    await expect(load).toBeVisible();
    const rows = page.getByRole('listitem');
    const truck = rows.filter({ has: deploy });
    const truckRow = await truck.boundingBox();
    const infantryRow = await rows.filter({ has: button('deploy infantry') }).boundingBox();
    const fuel = truck.getByText('starting fuel 256/256', { exact: true });
    await expect(fuel).toBeVisible();
    expect(truckRow.height).toBe(infantryRow.height + (await fuel.boundingBox()).height);
    const left = await load.boundingBox();
    const right = await deploy.boundingBox();
    expect(left.y).toBe(right.y);
    expect(left.x + left.width).toBeLessThanOrEqual(right.x);
    expect(right.x + right.width).toBeLessThanOrEqual(truckRow.x + truckRow.width);
  };
  await factoryButton.tap();
  await expectCompactTruck();
  await button('load truck').tap();
  await expect(button('deploy empty')).toBeEnabled();
  const landscape = page.viewportSize();
  await page.setViewportSize({ width: 619, height: 541 });
  const choices = picker.getByRole('list', { name: 'available cargo' });
  await expect(choices.getByRole('listitem').first()).toBeInViewport({ ratio: 1 });
  await page.setViewportSize(landscape);
  await cargo(/field gun/).tap();
  await button('back to factory').tap();
  await button('load truck').tap();
  await expect(cargo(/field gun/)).not.toBeChecked();
  await cargo(/infantry/).tap();
  await cargo(/supply crate/).tap();
  await expect(cargo(/field gun/)).toBeDisabled();
  await expect(picker.getByText('2 / 2 berths filled')).toBeVisible();
  await expectDeploymentFooter();
  await button('choose deployment square').tap();
  await board.getByRole('button', { name: /at \(3, 3\)$/ }).tap();
  await page.getByRole('tab', { name: 'details' }).tap();
  await expectLoad('infantry', 'supply crate 1');
  await page.getByRole('tab', { name: 'orders' }).tap();
  await button('hold position').tap();
  await button('proceed without unloading').tap();
  await preview.tap();
  await expectLoad('infantry', 'supply crate 1');
  await button('close').tap();
  await factoryButton.tap();
  await button('revoke truck deployment').tap();
  await expect(button('deploy supply crate')).toBeEnabled();
  await expect(button('deploy infantry')).toBeEnabled();

  await page.setViewportSize({ width: 1440, height: 900 });
  await expectCompactTruck();
  await button('load truck').click();
  await expect(picker.getByText('4 road · 8 other')).toBeVisible();
  await cargo(/field gun/).click();
  await cargo(/512 \/ 1024 fuel/).click();
  await expect(picker.getByText('6 road · 12 other')).toBeVisible();
  await expect(picker.getByText('0 of 768')).toBeVisible();
  await expectDeploymentFooter();
  await button('choose deployment square').click();
  await board.getByRole('button', { name: /at \(3, 3\)$/ }).click();
  await expectLoad('field gun', 'fuel drums 1');
  await page.keyboard.press('m');
  await button('move to (4, 3)').click();
  await button('proceed without unloading').click();
  await preview.click();
  await expectLoad('field gun', 'fuel drums 1');
  await button('submit turn').click();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await preview.click();
  await expectLoad('field gun', 'fuel drums 1');
  const { game: saved } = await graphql(page, `{ game(id: ${id}) {
    factory { submitted { deployments { preload { crates passengers drums } } } }
  } }`);
  expect(saved.factory.submitted.deployments).toEqual([
    { preload: { crates: 0, passengers: [gun.id], drums: [512] } },
  ]);
  await peerSubmit(9);
  const { game } = await graphql(page, `{ game(id: ${id}) {
    scenario { units { id location { ... on Aboard { carrierId } ... on OnMap { position { x y } } }
      resources { supplyCargo { kind current } } } }
  } }`);
  expect(game.scenario.units.find(unit => unit.id === gun.id).location).toEqual({ carrierId: truck.id });
  const deployed = game.scenario.units.find(unit => unit.id === truck.id);
  expect(deployed.location).toEqual({ position: { x: 4, y: 3 } });
  // The loaded truck uses 12 fuel on grass and refills from its own drum.
  expect(deployed.resources.supplyCargo).toEqual([{ kind: 'FUEL', current: 500 }]);
});

test('a preloaded truck reserves a new crate and unloads it on its deployment turn', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'INFANTRY' }]);
  await prepare(3, []);
  await page.goto(url);
  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  const button = name => page.getByRole('button', { name, exact: true });
  const buy = button('buy supply crate for $64');
  const refund = button('refund supply crate purchase');
  await factoryButton.tap();
  await buy.tap();
  await buy.tap();
  await expect(refund).toHaveCount(2);
  await button('done').tap();
  const load = async () => {
    await factoryButton.tap();
    await button('load truck').tap();
    await page.getByRole('checkbox', { name: /infantry/ }).tap();
    await page.getByRole('checkbox', { name: /supply crate/ }).first().tap();
    await button('choose deployment square').tap();
    await board.getByRole('button', { name: /at \(3, 3\)$/ }).tap();
  };
  const unload = page.getByRole('dialog', { name: 'unload', exact: true });
  const holdAndDismount = async () => {
    await load();
    await button('hold position').tap();
    await unload.getByRole('checkbox', { name: /infantry/ }).tap();
    await button('choose unload squares').tap();
    await button('unload at (3, 4)').tap();
  };
  await holdAndDismount();
  await button('cancel truck order').tap();
  await expect(board.getByRole('button', { name: /^player 1 truck / })).toHaveCount(0);
  await holdAndDismount();
  await button('hold remaining infantry').tap();
  await factoryButton.tap();
  // Only the spare crate can be refunded while the truck reserves the other.
  await expect(refund).toHaveCount(1);
  await refund.tap();
  await expect(page.getByLabel('available cash')).toHaveText('$4,472');
  await expect(refund).toHaveCount(0);
  await button('revoke truck deployment').tap();
  await expect(refund).toBeEnabled();
  await expect(button('deploy infantry')).toBeEnabled();
  await button('done').tap();
  await load();
  await button('move').tap();
  await button('move to (4, 3)').tap();
  await unload.getByRole('checkbox', { name: /infantry/ }).tap();
  await unload.getByRole('checkbox', { name: /supply crate/ }).tap();
  await button('choose unload squares').tap();
  await expect(button('unload at (3, 3)')).toHaveCount(0);
  await button('unload at (4, 4)').tap();
  await button('unload supply crate at (4, 2)').tap();
  await button('infantry').tap();
  await expect(button('ambush')).toBeDisabled();
  await button('move').tap();
  await button('move to (5, 4)').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(board.locator('[data-freight-unload="supply"]')).toHaveCount(1);
  await expect(board.locator('[data-planned-unloads="1"]')).toHaveCount(1);
  await peerSubmit(4);
  const { game } = await graphql(page, `{ game(id: ${id}) {
    scenario { units { kind location { ... on OnMap { position { x y } } } }
      supplyCrates { position { x y } } }
  } }`);
  const position = kind => game.scenario.units.find(unit => unit.kind === kind).location.position;
  expect(position('TRUCK')).toEqual({ x: 4, y: 3 });
  expect(position('INFANTRY')).toEqual({ x: 5, y: 4 });
  expect(game.scenario.supplyCrates).toContainEqual({ position: { x: 4, y: 2 } });
});

test('a deploying truck can drop a fuel drum and load supplies at a depot', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  const depot = { x: 5, y: 3 };
  const drumExit = { x: 5, y: 4 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'SUPPLY_CRATE' }]);
  for (let turn = 3; turn <= 5; turn++) await prepare(turn, []);
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  const button = name => page.getByRole('button', { name, exact: true });
  const preload = page.getByRole('dialog', { name: 'load & deploy truck' });
  const unload = page.getByRole('dialog', { name: 'unload', exact: true });
  const picker = page.getByRole('dialog', { name: 'load supply crates', exact: true });
  const drumMarker = board.locator('[data-freight-unload="fuel"]');
  const planDrumDrop = async () => {
    await button('load truck').tap();
    await preload.getByRole('checkbox', { name: /supply crate/ }).tap();
    await preload.getByRole('checkbox', { name: /fuel/ }).tap();
    await button('choose deployment square').tap();
    await button('deploy at (3, 3)').tap();
    await button('move').tap();
    await board.locator('#building-battlefield-tile-5-3').tap();
    await unload.getByRole('checkbox', { name: /fuel drum/ }).tap();
    await button('choose unload squares').tap();
    await button('unload fuel drums at (5, 4)').tap();
    await expect(picker.getByText('0 / 1 berths selected')).toBeVisible();
  };

  await factoryButton.tap();
  await planDrumDrop();
  await button('proceed without loading').tap();
  await expect(picker).toHaveCount(0);
  await expect(drumMarker).toHaveCount(1);
  await factoryButton.tap();
  await button('revoke truck deployment').tap();

  await planDrumDrop();
  await picker.getByRole('checkbox', { name: /supply crate/ }).first().tap();
  await button('load cargo').tap();
  await expect(drumMarker).toHaveCount(1);
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await expect(drumMarker).toHaveCount(1);
  await page.reload();
  await expect(button('turn submitted')).toBeVisible();
  await expect(drumMarker).toHaveCount(1);
  await peerSubmit(6);

  const { game } = await graphql(page, `{ game(id: ${id}) {
    scenario {
      units { kind location { ... on OnMap { position { x y } } } resources { supplyCargo { kind } } }
      supplyCrates { position { x y } stock { kind } }
    }
  } }`);
  const truck = game.scenario.units.find(unit => unit.kind === 'TRUCK');
  expect(truck.location.position).toEqual(depot);
  expect(truck.resources.supplyCargo.map(cargo => cargo.kind)).toEqual(['SUPPLY', 'SUPPLY']);
  expect(game.scenario.supplyCrates).toContainEqual({ position: drumExit, stock: { kind: 'FUEL' } });
});

test('a deploying truck can leave a planned crate or load it before moving', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await prepare(2, [{ factory, product: 'SUPPLY_CRATE' }]);
  await prepare(3, []);
  await page.goto(url);
  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const button = name => page.getByRole('button', { name, exact: true });
  const factoryButton = board.getByRole('button', { name: /^player 1 factory/ });
  // The city at (2, 1) keeps the crate visible for pickup on the next turn.
  const exit = board.getByRole('button', { name: /at \(2, 2\)$/ });
  const truck = board.getByRole('button', { name: /^player 1 truck / });
  const choice = page.getByRole('checkbox', { name: /supply crate on ground/ });
  await factoryButton.tap();
  await button('deploy supply crate').tap();
  await exit.tap();
  await factoryButton.tap();
  await button('deploy truck').tap();
  await exit.tap();
  await expect(choice).toBeVisible();
  await button('proceed without loading').tap();
  await button('hold position').tap();
  await expect(board.locator('[data-freight-unload="supply"]')).toHaveCount(1);
  await expect(board.locator('[data-unit-freight]')).toHaveCount(0);
  await factoryButton.tap();
  await button('revoke truck deployment').tap();
  await button('deploy truck').tap();
  await exit.tap();
  await choice.tap();
  await button('load cargo').tap();
  await button('hold position').tap();
  await expect(truck).toHaveAccessibleName(/freight: 1/);
  await expect(board.locator('[data-freight-unload="supply"]')).toHaveCount(0);
  await factoryButton.tap();
  await button('revoke supply crate deployment').tap();
  await expect(board.locator('[data-unit-freight]')).toHaveCount(0);
  await button('deploy supply crate').tap();
  await truck.tap();
  await expect(truck).toHaveAccessibleName(/freight: 1/);
  await factoryButton.tap();
  await button('revoke truck deployment').tap();
  await button('done').tap();
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await peerSubmit(4);

  await page.setViewportSize({ width: 1440, height: 900 });
  await page.reload();
  await factoryButton.click();
  await button('deploy truck').click();
  await button('supply crate').click();
  await choice.click();
  await button('load cargo').click();
  await expect(button('supply crate')).toHaveCount(0);
  await expect(button('move (m)')).toBeFocused();
  await page.keyboard.press('m');
  await button('move to (4, 3)').click();
  await expect(truck).toHaveAccessibleName(/freight: 1/);
  await button('submit turn').tap();
  await expect(button('turn submitted')).toBeVisible();
  await page.reload();
  await expect(truck).toHaveAccessibleName(/freight: 1/);
  await peerSubmit(5);
  await expectTruckCarryingCrate(page, id);
});

test('narrow factories open on ready storage and keep the selected tab while editing', factorySession, async ({ page, request }) => {
  const { prepare, url } = await startFactoryGame(page, request);
  const factory = { x: 2, y: 3 };
  await prepare(1, [{ factory, product: 'TRUCK' }]);
  await page.setViewportSize({ width: 568, height: 320 });
  await page.goto(url);

  const board = page.getByRole('group', { name: 'battlefield', exact: true });
  const building = board.getByRole('button', { name: /^player 1 factory/ });
  const dialog = page.getByRole('dialog', { name: 'factory', exact: true });
  const tab = name => dialog.getByRole('tab', { name, exact: true });
  const button = name => dialog.getByRole('button', { name, exact: true });
  const selected = name => expect(tab(name)).toHaveAttribute('aria-selected', 'true');
  await building.tap();
  await selected('purchase');
  await expect(tab('production (1)')).toBeVisible();
  await expect(tab('storage (0)')).toBeVisible();
  const products = dialog.getByRole('button', { name: /^buy / });
  await expect(products).toHaveCount(5);
  for (const product of await products.all()) {
    await expect(product).toBeInViewport({ ratio: 1 });
    expect((await product.boundingBox()).height).toBeGreaterThanOrEqual(44);
  }
  await expect(button('done')).toBeInViewport({ ratio: 1 });
  await button('done').tap();

  await prepare(2, [{ factory, product: 'INFANTRY' }, { factory, product: 'SUPPLY_CRATE' }]);
  await page.reload();
  await building.tap();
  await selected('storage (2)');
  await expect(button('load truck')).toBeInViewport({ ratio: 1 });
  await expect(button('deploy supply crate')).toBeInViewport({ ratio: 1 });
  await tab('storage (2)').press('ArrowLeft');
  await expect(tab('production (1)')).toBeFocused();
  const panel = dialog.getByRole('tabpanel');
  await expect(panel).toContainText('1 turn remaining');
  await expect(panel.getByText('open slot', { exact: true })).toHaveCount(3);
  await tab('purchase').tap();
  await button('buy supply crate for $64').tap();
  await selected('purchase');
  await expect(tab('production (1)')).toBeVisible();
  await tab('storage (3)').tap();
  await button('refund supply crate purchase').tap();
  await selected('storage (2)');
  await expect(button('refund supply crate purchase')).toHaveCount(0);
  await tab('production (1)').tap();

  await page.setViewportSize({ width: 768, height: 375 });
  await expect(dialog.getByRole('tablist')).toHaveCount(0);
  for (const name of ['purchase', 'production', 'storage']) {
    await expect(dialog.getByRole('region', { name, exact: true })).toBeVisible();
  }
  await page.setViewportSize({ width: 767, height: 375 });
  await selected('production (1)');
  await button('done').tap();
  await building.tap();
  await selected('storage (2)');
  await button('load truck').tap();
  await page.getByRole('button', { name: 'back to factory' }).tap();
  await expect(button('deploy truck')).toBeFocused();
  await button('deploy supply crate').tap();
  await expect(dialog).toBeHidden();
  await page.keyboard.press('Escape');
  await expect(button('deploy supply crate')).toBeFocused();
  await button('deploy supply crate').tap();
  await board.getByRole('button', { name: /at \(3, 3\)$/ }).tap();
  await building.tap();
  await selected('storage (1)');
  await button('revoke supply crate deployment').tap();
  await selected('storage (2)');
});

test('factory unit prices include starting supplies in reserved and settled cash', factorySession, async ({ page, request }) => {
  const { peerSubmit, url } = await startFactoryGame(page, request);
  await page.goto(url);
  const header = page.getByRole('region', { name: 'game header', includeHidden: true });
  const headerCash = header.getByTitle(/^cash /);
  const factory = page.getByRole('button', { name: /^player 1 factory/ });
  const dialog = page.getByRole('dialog', { name: 'factory', exact: true });
  const cash = dialog.getByLabel('available cash');
  const income = dialog.getByLabel('estimated income');
  const button = name => dialog.getByRole('button', { name, exact: true });
  const infantry = button('buy infantry for $1,072');
  const truck = button('buy truck for $2,072');
  await factory.tap();
  await expect(cash).toHaveText('$3,072');
  await expect(income).toHaveText('$1,536 per turn');
  const landscape = page.viewportSize();
  for (const size of [{ width: 667, height: 320 }, landscape]) {
    await page.setViewportSize(size);
    await expect(income).toBeInViewport({ ratio: 1 });
    const balanceBox = await cash.boundingBox();
    const incomeBox = await income.boundingBox();
    expect(incomeBox.y).toBe(balanceBox.y);
    expect(incomeBox.x).toBeGreaterThan(balanceBox.x + balanceBox.width);
  }
  const cashColor = await headerCash.evaluate(element => getComputedStyle(element).color);
  await expect(cash).toHaveCSS('color', cashColor);
  await expect(button('buy field gun for $4,224')).toBeDisabled();
  await expect(button('buy tank for $8,224')).toBeDisabled();
  await infantry.tap();
  await expect(cash).toHaveText('$2,000');
  await expect(headerCash).toHaveText('cash $2,000');
  await expect(truck).toBeDisabled();
  await button('revoke infantry purchase').tap();
  await expect(headerCash).toHaveText('cash $3,072');
  await truck.tap();
  await expect(cash).toHaveText('$1,000');
  await expect(income).toHaveText('$1,536 per turn');
  await expect(infantry).toBeDisabled();
  await button('done').tap();
  await expect(headerCash).toHaveText('cash $1,000');
  const submit = page.getByRole('button', { name: 'submit turn', exact: true });
  await submit.tap();
  const waiting = page.getByRole('button', { name: 'turn submitted', exact: true });
  await expect(waiting).toBeVisible();
  await expect(headerCash).toHaveText('cash $1,000');
  await page.reload();
  await expect(waiting).toBeVisible();
  await expect(headerCash).toHaveText('cash $1,000');
  await peerSubmit(1);
  await expect(header.getByRole('status')).toHaveText('turn 2');
  await expect(submit).toBeEnabled();
  await expect(header.getByText('$2,536', { exact: true })).toBeVisible();
  await factory.tap();
  await expect(cash).toHaveText('$2,536');
});

test('a full factory can buy and deploy supply crates immediately', factorySession, async ({ page, request }) => {
  const { id, peerSubmit, prepare, url } = await startFactoryGame(page, request);
  // Save enough to afford five infantry, so only the slot limit blocks the fifth.
  await prepare(1, []);
  await prepare(2, []);
  await page.goto(url);

  const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
  const factory = battlefield.getByRole('button', { name: /^player 1 factory/ });
  const badge = battlefield.locator('[data-factory-ready]');
  const dialog = page.getByRole('dialog', { name: 'factory', exact: true });
  const buy = dialog.getByRole('button', { name: 'buy supply crate for $64', exact: true });
  const infantry = dialog.getByRole('button', { name: 'buy infantry for $1,072', exact: true });
  const cash = dialog.getByLabel('available cash');
  const production = dialog.getByRole('region', { name: 'production', exact: true });
  const open = production.getByText('open slot', { exact: true });
  const slots = production.getByRole('listitem');
  const storage = dialog.getByRole('region', { name: 'storage', exact: true });
  const deploy = storage.getByRole('button', { name: 'deploy supply crate', exact: true });
  const refund = storage.getByRole('button', { name: 'refund supply crate purchase', exact: true });
  const done = dialog.getByRole('button', { name: 'done', exact: true });
  const submit = page.getByRole('button', { name: 'submit turn', exact: true });
  const turn = page.getByRole('region', { name: 'game header' }).getByRole('status');

  await factory.tap();
  await expect(open).toHaveCount(4);
  for (let i = 0; i < 4; i++) await infantry.tap();
  await expect(open).toHaveCount(0);
  await expect(slots.filter({ hasText: '2 turns remaining' })).toHaveCount(4);
  await expect(infantry).toBeDisabled();
  await expect(cash).toHaveText('$1,856');
  await buy.tap();
  await expect(cash).toHaveText('$1,792');
  await buy.tap();
  await expect(cash).toHaveText('$1,728');
  await expect(production).not.toContainText('supply crate');
  await expect(deploy).toHaveCount(2);
  await expect(refund).toHaveCount(2);
  await done.tap();
  await expect(page.getByRole('region', { name: 'game header' })).toContainText('cash $1,728');
  await expect(badge).toHaveCount(1);
  await expect(factory).toHaveAccessibleName('player 1 factory, deployment available');
  const planned = battlefield.locator('[data-freight-unload="supply"]');
  const place = async () => {
    await deploy.first().tap();
    await expect(battlefield.locator('[data-freight-unload-preview="supply"]')).toHaveCount(4);
    await battlefield.getByRole('button', { name: /at \(3, 3\)$/ }).tap();
    await expect(planned).toHaveCount(1);
  };
  await factory.tap();
  await expect(deploy).toHaveCount(2);
  await deploy.first().press('Enter');
  await expect(dialog).toBeHidden();
  await page.keyboard.press('Escape');
  await expect(deploy.first()).toBeFocused();
  await place();
  await expect(badge).toHaveCount(1);
  await factory.tap();
  await expect(deploy).toHaveCount(1);
  await expect(refund).toHaveCount(1);
  await dialog.getByRole('button', { name: 'revoke supply crate deployment' }).tap();
  await expect(planned).toHaveCount(0);
  await expect(refund).toHaveCount(2);
  await place();
  await submit.tap();
  await expect(page.getByRole('button', { name: 'turn submitted' })).toBeVisible();
  await expect(badge).toHaveCount(0);
  await page.reload();
  await expect(planned).toHaveCount(1);
  await factory.tap();
  await expect(deploy).toBeDisabled();
  await expect(refund).toHaveCount(0);
  await expect(cash).toHaveText('$1,728');
  await done.tap();
  await peerSubmit(3);
  await expect(turn).toHaveText('turn 4');
  await expect(submit).toBeEnabled();
  // The east exit is beyond city sight once the crate is on the ground.
  await expect(battlefield.getByRole('button', { name: 'supply crate · last seen', exact: true })).toBeVisible();
  const { game } = await graphql(page,
    `{ game(id: ${id}) { scenario { supplyCrates { position { x y } stock { current } } } } }`);
  expect(game.scenario.supplyCrates).toEqual([{ position: { x: 3, y: 3 }, stock: { current: 256 } }]);
  await expect(badge).toHaveCount(1);
  await factory.tap();
  await expect(cash).toHaveText('$3,264');
  await expect(slots.filter({ hasText: '1 turn remaining' })).toHaveCount(4);
  await expect(refund).toHaveCount(0);
  await expect(deploy).toHaveCount(1);
  await deploy.tap();
  await battlefield.getByRole('button', { name: /at \(2, 4\)$/ }).tap();
  await expect(badge).toHaveCount(0);
  await factory.tap();
  await dialog.getByRole('button', { name: 'revoke supply crate deployment' }).tap();
  await done.tap();
  await expect(badge).toHaveCount(1);
});

test('canceling surrender and closing help restore focus to their opening controls', gameSession, async ({ page }) => {
  await openGame(page);
  const button = name => page.getByRole('button', { name, exact: true });
  await expect(button('surrender')).toHaveCount(0);
  await button('menu').tap();
  const surrender = page.getByRole('dialog', { name: 'menu', exact: true })
    .getByRole('button', { name: 'surrender', exact: true });
  const keepFighting = button('keep fighting');
  await surrender.tap();
  await expect(keepFighting).toBeFocused();
  await keepFighting.tap();
  await expect(surrender).toBeFocused();

  await button('home').tap();
  await expect(keepFighting).toBeFocused();
  await page.keyboard.press('Escape');
  const closeMenu = page.getByRole('dialog', { name: 'menu', exact: true })
    .getByRole('button', { name: 'close', exact: true });
  await expect(closeMenu).toBeFocused();
  await closeMenu.tap();
  await expect(button('menu')).toBeFocused();

  await page.getByRole('button', { name: /tank 11$/ }).tap();
  await button('about orders').tap();
  await expect(page.getByRole('dialog')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(button('about orders')).toBeFocused();
});

test('home from a finished game leaves without checking status or surrendering', gameSession, async ({ page }) => {
  await openGame(page);
  const id = JSON.stringify(page.url().split('/').pop());
  await graphql(page, `mutation { resignGame(id: ${id}) { id } }`);
  const result = page.getByRole('dialog', { name: 'game over', exact: true });
  await result.getByRole('button', { name: 'return to battlefield' }).tap();

  const requests = [];
  page.on('request', request => {
    if (new URL(request.url()).pathname === '/graphql') {
      requests.push(request.postDataJSON()?.query ?? '');
    }
  });
  await page.getByRole('button', { name: 'menu', exact: true }).tap();
  await expect(page.getByRole('button', { name: 'surrender', exact: true })).toBeDisabled();
  await page.getByRole('button', { name: 'home', exact: true }).tap();
  await expect(page.getByRole('button', { name: 'create a lobby' })).toBeVisible();
  expect(requests.some(query => /\b(game|resignGame)\s*\(/.test(query))).toBe(false);
});

const retiredGameTest = test.extend({
  expectedHttpError: {
    matches: response =>
      response.status() === 410 && new URL(response.url()).pathname === '/graphql',
  },
});

retiredGameTest('home succeeds when the session retires during surrender', gameSession, async ({ page }) => {
  await openGame(page);
  await page.route('**/graphql', route => {
    const query = route.request().postDataJSON()?.query ?? '';
    return /\bresignGame\s*\(/.test(query) ? route.fulfill({ status: 410 }) : route.continue();
  });
  await page.getByRole('button', { name: 'menu', exact: true }).tap();
  await page.getByRole('button', { name: 'home', exact: true }).tap();
  await page.getByRole('button', { name: 'surrender and go home', exact: true }).tap();
  await expect(page.getByRole('button', { name: 'create a lobby' })).toBeVisible();
});

retiredGameTest('an initial game load failure still offers retry', gameSession, async ({ page }) => {
  await openGame(page);
  await page.route('**/graphql', route => {
    const query = route.request().postDataJSON()?.query ?? '';
    return /\bgameEntry\s*\(/.test(query) ? route.fulfill({ status: 410 }) : route.continue();
  });
  await page.reload();

  await expect(page.getByText('game unavailable', { exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'retry', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'return home', exact: true })).toBeVisible();
});

for (const expired of ['retired release', 'missing session']) {
  retiredGameTest(`the battlefield stays inspectable after a ${expired}`, gameSession, async ({ page }) => {
    await page.clock.install();
    await openGame(page);
    const gameUrl = page.url();
    const id = JSON.stringify(gameUrl.split('/').pop());
    const battlefield = page.getByRole('group', { name: 'battlefield', exact: true });
    const panel = page.getByRole('complementary', { name: 'selection panel' });
    const finished = expired === 'missing session';
    if (finished) {
      await graphql(page, `mutation { resignGame(id: ${id}) { id } }`);
      const result = page.getByRole('dialog', { name: 'game over', exact: true });
      await result.getByRole('button', { name: 'return to battlefield' }).tap();
    }

    const chat = page.getByRole('button', { name: 'chat', exact: true });
    await chat.tap();
    const transcript = page.getByRole('dialog', { name: 'chat', exact: true });
    await transcript.getByRole('textbox', { name: 'chat message' }).fill('final positions');
    await transcript.getByRole('button', { name: 'send', exact: true }).tap();
    await expect(page.getByText('commander: final positions')).toBeVisible();

    const tank = battlefield.getByRole('button', { name: /tank 11$/ });
    await tank.tap();
    await expect(panel).toBeVisible();
    let requests = 0;
    await page.route('**/graphql', route => {
      const query = route.request().postDataJSON()?.query ?? '';
      if (!/\b(game|chat)\s*\(/.test(query)) return route.continue();
      requests++;
      if (expired === 'retired release') return route.fulfill({ status: 410 });
      return route.fulfill({
        json: { errors: [{
          message: 'this session no longer exists.',
          extensions: { code: 'SESSION_NOT_FOUND' },
        }] },
      });
    });

    await expect.poll(() => requests).toBeGreaterThan(0);
    const status = page.getByRole('button', {
      name: finished ? 'game over' : 'game unavailable',
      exact: true,
    });
    await expect(status).toBeDisabled();
    const requestsAfterExpiration = requests;
    await page.clock.runFor(3000);
    expect(requests).toBe(requestsAfterExpiration);
    await expect(page).toHaveURL(gameUrl);
    await expect(battlefield).toBeVisible();
    await expect(panel).toBeVisible();
    await expect(page.getByRole('region', { name: 'unit orders' })).toHaveCount(0);
    await expect(page.getByRole('dialog')).toHaveCount(0);
    await expect(page.getByRole('alert')).toHaveCount(0);

    await panel.getByRole('button', { name: 'close', exact: true }).tap();
    await expect(panel).toBeHidden();
    await tank.tap();
    await expect(panel).toBeVisible();
    await chat.tap();
    await expect(transcript.getByText('commander: final positions')).toBeVisible();
    await expect(transcript.getByRole('textbox')).toHaveCount(0);
    await transcript.getByRole('button', { name: 'close', exact: true }).tap();

    await page.getByRole('button', { name: 'menu', exact: true }).tap();
    await page.getByRole('button', { name: 'home', exact: true }).tap();
    await expect(page.getByRole('button', { name: 'create a lobby' })).toBeVisible();
  });
}

test('game over offers another match after entering through matchmaking', interaction, async ({ page, browser, baseURL }) => {
  const opponent = await browser.newContext({ baseURL });
  const paired = Promise.withResolvers();
  const releasePoll = Promise.withResolvers();
  const roomField = /\bmatchmakingRoom\s*\(/;
  let checkingClosure = false;
  try {
    await page.route('**/graphql', async route => {
      const payload = route.request().postDataJSON();
      const query = payload?.query ?? '';
      if (roomField.test(query)) {
        if (!checkingClosure) {
          // Exercise a real room rejection before pairing.
          const invalidTicket = query.replace(/\bticket\s*:\s*"[^"]*"/, 'ticket: "invalid"');
          return route.continue({ postData: { ...payload, query: invalidTicket } });
        }
        await paired.promise;
      } else if (checkingClosure && /\bpollMatchMaking\s*\(/.test(query)) {
        // Let the room closure reach the browser while the queue poll is pending.
        await releasePoll.promise;
      }
      return route.continue();
    });

    await page.goto('/match-making');
    await page.getByLabel('user name', { exact: true }).fill('commander');
    await page.getByRole('button', { name: 'find a game', exact: true }).tap();
    const leaveQueue = page.getByRole('button', { name: 'leave queue', exact: true });
    const chatError = page.getByRole('alert');
    await expect(leaveQueue).toBeEnabled();
    await expect(chatError).toHaveText('this matchmaking visit is no longer waiting.');

    checkingClosure = true;
    await graphql(opponent, '{ matchMaking { __typename } }');
    const { joinMatchMaking } = await graphql(opponent,
      'mutation { joinMatchMaking(name: "scout") { ... on MatchMakingMatched { gameId } } }');
    const { gameId } = joinMatchMaking;
    expect(gameId).toBeTruthy();
    paired.resolve();
    await expect(chatError).toHaveCount(0);
    await expect(leaveQueue).toBeVisible();
    releasePoll.resolve();
    await page.waitForURL(url => url.pathname === `/game/${gameId}`, { timeout: 25_000 });
    await expect(page.getByRole('group', { name: 'battlefield', exact: true })).toBeVisible();

    await graphql(opponent, `mutation { resignGame(id: ${JSON.stringify(gameId)}) { id } }`);
    await page.setViewportSize({ width: 667, height: 260 });
    await page.reload();

    const dialog = page.getByRole('dialog', { name: 'game over', exact: true });
    const findAnotherMatch = dialog.getByRole('button', { name: 'find another match', exact: true });
    await expect(findAnotherMatch).toBeInViewport({ ratio: 1 });

    await page.setViewportSize({ width: 852, height: 393 });
    const feedback = dialog.getByRole('button', { name: 'give feedback', exact: true });
    await expect(feedback).toBeInViewport({ ratio: 1 });
    const dialogBox = await dialog.boundingBox();
    const heading = dialog.getByRole('heading', { name: / wins$/ });
    const resultPanel = heading.locator('..');
    const resultBox = await resultPanel.boundingBox();
    const headingBox = await heading.boundingBox();
    const thanksBox = await dialog.getByText(/^thanks for playing!/).filter({ visible: true }).boundingBox();
    expect(dialogBox.y).toBe(0);
    expect(dialogBox.height).toBe(393);
    expect(dialogBox.height - resultBox.y - resultBox.height).toBeLessThan(20);
    expect(headingBox.y - resultBox.y).toBeLessThan(16);
    expect(thanksBox.y - resultBox.y).toBeLessThan(16);

    await findAnotherMatch.focus();
    await findAnotherMatch.press('Enter');
    await expect(page).toHaveURL('/match-making');
    await expect(page.getByLabel('user name', { exact: true })).toHaveValue('commander');
    await expect(page.getByRole('button', { name: 'find a game', exact: true })).toBeEnabled();
  } finally {
    paired.resolve();
    releasePoll.resolve();
    await opponent.close();
  }
});

async function openMobileDetails(page) {
  await openGame(page);
  await page.getByRole('button', { name: /tank 11$/ }).click();
  await page.getByRole('tab', { name: 'details', exact: true }).click();
}

async function submitReportTurn(page) {
  const submit = page.getByRole('button', { name: 'submit turn', exact: true });
  const retry = page.getByRole('alert', { name: 'couldn’t submit turn' })
    .getByRole('button', { name: 'try again', exact: true });
  const confirm = page.getByRole('button', { name: 'submit anyway', exact: true });

  await submit.click();
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    const response = page.waitForResponse(candidate =>
      new URL(candidate.url()).pathname.endsWith('/graphql') &&
      candidate.request().method() === 'POST' &&
      /\bsubmitTurn\s*\(/.test(candidate.request().postDataJSON()?.query ?? '')
    );
    await confirm.click();
    const result = await (await response).json();
    const errors = result.errors ?? [];
    const busy = errors.length === 1 && errors[0].extensions?.code === 'GAME_BUSY';
    if (!busy || attempt === 3) {
      expect(errors, 'turn submission errors').toEqual([]);
      return;
    }
    await retry.click();
  }
}

async function openResolvedTurnReport(page) {
  const url = await createGame(page);
  await page.addInitScript(() => localStorage.setItem('fightlines.localStorage', JSON.stringify({
    audioMuted: true, welcomeBriefingDismissed: true,
    skipTurnIntroduction: false,
  })));
  await page.goto(url);
  await page.getByRole('button', { name: 'begin turn', exact: true }).click();
  await submitReportTurn(page);
  const id = JSON.stringify(url.split('/').pop());
  await expect.poll(async () => {
    const { game } = await graphql(page, `{ game(id: ${id}) { turnNumber } }`);
    return game.turnNumber;
  }).toBe(2);
  // Reload exercises the normal introduction with its retained previous-turn report.
  await page.reload();
  const dialog = page.getByRole('dialog', { name: 'turn 2', exact: true });
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('dd')).toHaveCount(4);
  return dialog;
}

async function expectReportFits(page, dialog, { width, height }) {
  await page.setViewportSize({ width, height });
  await expect.poll(() => dialog.evaluate(element => {
    const body = element.querySelector('form').parentElement;
    return body.scrollHeight - body.clientHeight;
  }), { message: `Turn report must fit without vertical scrolling at ${width}x${height}` }).toBeLessThanOrEqual(1);
  await expect.poll(() => dialog.evaluate(element => {
    const body = element.querySelector('form').parentElement;
    const actions = body.querySelector('form');
    return body.getBoundingClientRect().bottom - actions.getBoundingClientRect().bottom;
  }), { message: `Actions must sit at the bottom at ${width}x${height}` }).toBeLessThanOrEqual(16);
  for (const metric of await dialog.locator('dt, dd').all()) {
    await expect(metric).toBeInViewport({ ratio: 1 });
  }
  await expect(dialog.getByRole('button', { name: 'begin turn', exact: true })).toBeInViewport({ ratio: 1 });
  await expect(dialog.getByRole('button', { name: 'replay turn', exact: true })).toBeInViewport({ ratio: 1 });
  await expect(dialog.getByRole('checkbox', { name: 'skip this dialog', exact: true })).toBeInViewport({ ratio: 1 });
}

test('order unloaded infantry, hold, and cancel the truck order', checkUnloadedInfantry);
