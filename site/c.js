'use strict';

const $ = selector => document.querySelector(selector);
const t = (zh, en) => document.documentElement.lang === 'en' ? en : zh;
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const dialog = $('.site-rule');
const hero = $('.hero');
const flow = $('.flow');
const hub = $('.hub');
const chooserBody = $('.chooser-body');
const cancelledState = $('.cancelled-state');
const reopen = $('.reopen-link');
const rail = $('.branches');
const watch = $('.watch');
const playLabel = watch.textContent;
const cue = $('.result');
const hint = $('.hint');
const pin = $('.pin-address');
const preview = $('.preview-address');
const url = $('.whole-address');
const privateLabel = t('隐私窗口', 'Private window');
const normalLabel = t('普通窗口', 'Normal window');

// 两处规则控件和首屏演示都以浏览器标识关联，顺序由静态页面决定。
const destinations = [...document.querySelectorAll('.account')];
const choices = [...document.querySelectorAll('.choice')].map((row, index) => {
  const end = destinations[index];
  const name = end.querySelector('strong').textContent;
  const label = end.querySelector('small');
  return {
    row, end, name, label,
    id: row.dataset.browser,
    normal: row.querySelector('.normal-choice'),
    privateButton: row.querySelector('.private-choice'),
    app: end.querySelector('.app-icon'),
    path: rail.children[index],
    email: end.title,
    account: label.textContent,
    badge: end.querySelector('.chosen'),
    accessibleName: end.getAttribute('aria-label'),
  };
});
let selected = choices[0];
let isPrivate = false;
let playback = null;
let pinned = false;
let optionKey = false;

function drawRoutes() {
  const bounds = rail.getBoundingClientRect();
  rail.setAttribute('viewBox', `0 0 ${bounds.width} ${bounds.height}`);
  for (const {row, app, path} of choices) {
    const from = row.getBoundingClientRect();
    const to = app.getBoundingClientRect();
    const start = from.top + from.height / 2 - bounds.top;
    const end = to.top + to.height / 2 - bounds.top;
    const x = to.left - bounds.left;
    path.setAttribute('d', `M0 ${start} C${x * .49} ${start} ${x * .51} ${end} ${x} ${end}`);
  }
}

function feedback(message, announceOnly = false) {
  hint.hidden = true;
  cue.classList.toggle('sr-only', announceOnly);
  cue.textContent = message;
}

function startHint() {
  cue.textContent = '';
  hint.hidden = false;
}

function address(open, pinOpen = false) {
  pinned = pinOpen;
  url.hidden = !open;
  pin.setAttribute('aria-expanded', String(open));
}

function highlight(item, priv, opened = false) {
  selected = item;
  isPrivate = priv;
  chooserBody.inert = item === null;
  cancelledState.hidden = item !== null;
  flow.classList.toggle('private-route', priv);
  for (const choice of choices) {
    const {row, normal, privateButton, end, app, path, name, account, label} = choice;
    const active = item === choice;
    const guest = active && priv;
    end.disabled = item === null;
    for (const node of [row, end, path]) node.classList.toggle('current', active);
    row.classList.toggle('incognito', guest);
    end.classList.toggle('incognito', guest);
    normal.setAttribute('aria-pressed', String(active && !guest));
    if (privateButton) privateButton.setAttribute('aria-pressed', String(guest));
    choice.badge.hidden = !(active && opened);
    end.setAttribute('aria-pressed', String(active && opened));
    end.setAttribute('aria-label', guest ? name + ' · ' + privateLabel : choice.accessibleName);
    end.title = guest ? name + ' · ' + privateLabel : choice.email;
    label.textContent = guest ? privateLabel : account;
    // 立即切换时，上一轮实线动画不能覆盖隐私路径的虚线。
    for (const node of [path, app]) {
      node.getAnimations().forEach(animation => animation.cancel());
    }
  }
}

function ruleMessage({name}, priv) {
  return priv
    ? t(`规则演示 · 将用 ${name} 的隐私窗口打开。`, `Rule demo · Would open in a private window in ${name}.`)
    : t(`规则演示 · 将用 ${name} 直接打开。`, `Rule demo · Would open directly in ${name}.`);
}

function choose(item, priv = false, automatic = false) {
  address(false);
  flow.classList.remove('receiving');
  if (priv && !item.privateButton) {
    highlight(item, false);
    feedback(t('Safari 在 Eligo 中只支持普通窗口，请选择其他浏览器。', 'Safari only offers normal windows in Eligo. Choose another browser for a private window.'));
    return;
  }
  highlight(item, priv, !automatic);
  // 手动选择在右侧显示结果。规则直接打开时，状态区同时给出反馈。
  feedback(priv
    ? t(`已用 ${item.name} 的隐私窗口打开`, `Opened in a private ${item.name} window`)
    : t(`已用 ${item.name} 打开 · ${item.account}`, `Opened in ${item.name} · ${item.account}`), !automatic);
  if (reduced.matches) return;
  const {path, app} = item;
  if (priv) {
    path.animate([{strokeDashoffset: 24}, {strokeDashoffset: 0}], {duration: 400, easing: 'ease-out'});
  } else {
    const length = path.getTotalLength();
    path.animate([{strokeDasharray: length, strokeDashoffset: length}, {strokeDasharray: length, strokeDashoffset: 0}],
      {duration: 360, easing: 'ease-out'});
  }
  app.animate([{scale: '1'}, {scale: '1.06'}, {scale: '1'}], {duration: 300, delay: 220});
}

function stopDemo() {
  clearTimeout(playback);
  playback = null;
  flow.classList.remove('receiving');
  watch.classList.remove('playing');
  watch.querySelector('span').textContent = playLabel;
}

function receive(again = false) {
  highlight(selected || choices[0], false);
  address(false);
  flow.classList.add('receiving');
  feedback(again
    ? t('同一条链接，这次用个人账号打开。', 'Same link, this time in your personal account.')
    : t('邮件里来了一条链接，用哪个浏览器打开？', 'A link from Mail. Which browser should open it?'));
}

watch.onclick = () => {
  if (playback) {
    stopDemo();
    startHint();
    return;
  }
  watch.classList.add('playing');
  watch.querySelector('span').textContent = t('停止演示', 'Stop demo');
  const steps = [
    [1300, () => receive()],
    [2200, () => choose(choices[0])],
    [1300, () => receive(true)],
    [2200, () => choose(choices[1])],
  ];
  let deadline = performance.now();
  function next() {
    if (!steps.length) return stopDemo();
    const [duration, act] = steps.shift();
    act();
    deadline += duration;
    playback = setTimeout(next, deadline - performance.now());
  }
  next();
};

function interrupt() {
  if (playback) {
    stopDemo();
    startHint();
  }
}
document.addEventListener('pointerdown', event => {
  if (!watch.contains(event.target)) interrupt();
});
document.addEventListener('focusin', event => {
  if (!watch.contains(event.target)) interrupt();
});
for (const item of choices) {
  item.normal.onclick = event => choose(item, event.shiftKey);
  if (item.privateButton) item.privateButton.onclick = () => choose(item, true);
  item.end.onclick = event => choose(item, event.shiftKey || (item === selected && isPrivate));
}

pin.onclick = () => address(!pinned, !pinned);
preview.onpointerenter = event => {
  if (!pinned && !playback && event.pointerType === 'mouse') address(true);
};
preview.onpointerleave = () => {
  if (!pinned && !optionKey) address(false);
};
$('.copy-address').onclick = async () => {
  try {
    await navigator.clipboard.writeText(url.textContent);
    feedback(t('已复制完整链接。', 'Full link copied.'));
  } catch {
    address(true, true);
    feedback(t('选中展开的网址即可复制。', 'Select the full URL above to copy it.'));
  }
};
function releaseOption() {
  if (optionKey && !pinned && !preview.matches(':hover')) address(false);
  optionKey = false;
}
document.addEventListener('keyup', event => { if (event.key === 'Alt') releaseOption(); });
window.addEventListener('blur', releaseOption);

// 首屏的 GitHub 规则与公司后台的试用规则互相独立，只在本页生效。
const lab = $('.rule-machine');
const ruleSelect = lab.querySelector('select');
const dialogSelect = dialog.querySelector('select');
const ruleStatus = $('.rule-status');
const ruleHint = ruleStatus.textContent;
const save = $('.save-rule');
const run = $('.run-rule');
const redo = $('.redo-rule');
let mailRule = null;

function readChoice(select) {
  const priv = select.value.endsWith('-private');
  const id = select.value.replace(/-private$/, '');
  return {item: choices.find(item => item.id === id), priv};
}
function syncIcon(select) {
  const {item} = readChoice(select);
  select.previousElementSibling.src = item.app.querySelector('img').src;
}
function updateRule(saved) {
  syncIcon(ruleSelect);
  lab.classList.remove('routed');
  save.hidden = saved;
  redo.hidden = run.hidden = !saved;
  ruleStatus.textContent = saved
    ? t('已保存。点上面的链接，试试下次怎么打开。', 'Saved. Try the link above to see what happens next.')
    : ruleHint;
}

ruleSelect.onchange = () => updateRule(false);
save.onclick = () => {
  updateRule(true);
  run.focus({preventScroll: true});
};
redo.onclick = () => {
  updateRule(false);
  ruleSelect.focus({preventScroll: true});
};
run.onclick = () => {
  lab.classList.add('routed');
  const {item, priv} = readChoice(ruleSelect);
  ruleStatus.textContent = ruleMessage(item, priv);
  if (!reduced.matches) {
    lab.querySelector('.mapping img').animate([{scale: '1'}, {scale: '1.16'}, {scale: '1'}], 360);
  }
};
function openRule() {
  interrupt();
  address(false);
  dialogSelect.value = selected.id + (isPrivate ? '-private' : '');
  syncIcon(dialogSelect);
  dialog.showModal();
}
$('.make-rule').onclick = openRule;
dialogSelect.onchange = () => syncIcon(dialogSelect);
$('.try-rule').onclick = () => {
  lab.showModal();
  ruleSelect.focus({preventScroll: true});
};
for (const panel of [dialog, lab]) {
  panel.querySelector('.close').onclick = () => panel.close();
  panel.onclick = event => {
    if (event.target !== panel) return;
    const box = panel.getBoundingClientRect();
    if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) panel.close();
  };
}
dialog.querySelector('.confirm-rule').onclick = () => {
  mailRule = readChoice(dialogSelect);
  dialog.close();
  choose(mailRule.item, mailRule.priv, true);
};

// 取消仅丢弃当前示例链接，已保存的域名规则仍用于下一次点击。
function cancelLink() {
  interrupt();
  optionKey = false;
  address(false);
  hint.hidden = true;
  cue.textContent = '';
  highlight(null, false);
  reopen.focus({preventScroll: true});
}
$('.cancel-link').onclick = cancelLink;

function clickMail() {
  if (mailRule) {
    choose(mailRule.item, mailRule.priv, true);
  } else {
    receive();
    flow.classList.remove('receiving');
  }
  const button = isPrivate ? selected.privateButton : selected.normal;
  button.focus({preventScroll: true});
}
$('.mail-link').onclick = $('.small-mail').onclick = reopen.onclick = clickMail;

// 只在演示桌面内响应外部点击。挂起、召回都移动同一个菜单项，避免重复。
function setupDeferredDemo(demo, chooser) {
  const outside = $('.defer-outside');
  const trigger = $('.menu-trigger');
  const browsers = [...chooser.querySelectorAll('.defer-browser')];
  const menu = $('.deferred-menu');
  const links = [...menu.querySelectorAll('.pending-link')];
  const notice = $('.defer-notice');
  const hint = $('#defer-hint');
  const startHint = hint.textContent;
  const pendingHint = t('已挂起。点菜单栏里的 Eligo，把它找回来。', 'Deferred. Click Eligo in the menu bar to get it back.');
  const done = $('.defer-done');
  const reset = $('.defer-reset');
  const confirm = $('.clear-confirm');
  const pending = () => [...menu.querySelectorAll('.pending-link:not([hidden])')];
  let current = links[0];

  function showMenu(open, focus = true) {
    menu.hidden = !open;
    trigger.setAttribute('aria-expanded', String(open));
    outside.hidden = !open && !current;
    outside.setAttribute('aria-label', open ? t('关闭菜单', 'Close menu') : startHint);
    notice.hidden = open || !done.hidden || current !== null;
    done.inert = open;
    if (open) hint.textContent = t('点一条挂起的链接，回到选择器。', 'Click a deferred link to bring back the chooser.');
    else if (!current) hint.textContent = done.hidden ? pendingHint : '';
    if (open) pending()[0].focus({preventScroll: true});
    else if (focus) trigger.focus({preventScroll: true});
  }
  function deferCurrent() {
    menu.prepend(current);
    current.hidden = false;
    current = null;
    chooser.hidden = true;
    trigger.disabled = false;
    showMenu(false);
  }
  function recall(link) {
    current = link;
    link.hidden = true;
    $('.link-name span').textContent = link.textContent.split(' — ')[0];
    chooser.hidden = false;
    done.hidden = true;
    showMenu(false, false);
    hint.textContent = t('链接回来了，选一个浏览器打开。', 'Your link is back. Choose a browser to open it.');
    browsers[0].focus({preventScroll: true});
  }
  function finish(message) {
    current = null;
    chooser.hidden = notice.hidden = menu.hidden = outside.hidden = true;
    trigger.setAttribute('aria-expanded', 'false');
    trigger.disabled = pending().length === 0;
    done.hidden = done.inert = false;
    done.querySelector('strong').textContent = message;
    hint.textContent = '';
    reset.focus({preventScroll: true});
  }

  outside.onclick = () => current ? deferCurrent() : showMenu(false);
  trigger.onclick = () => current ? deferCurrent() : showMenu(menu.hidden);
  for (const link of links) link.onclick = () => recall(link);
  for (const button of browsers) {
    button.onclick = () => {
      const name = button.lastElementChild.textContent;
      finish(t(`已用 ${name} 打开`, `Opened in ${name}`));
    };
  }
  const cancel = $('.defer-cancel');
  cancel.onclick = () => finish(t('已取消', 'Cancelled'));
  reset.onclick = () => {
    menu.prepend(...links);
    for (const link of links) link.hidden = false;
    trigger.disabled = false;
    recall(links[0]);
    hint.textContent = startHint;
  };

  $('.clear-links').onclick = () => {
    const count = pending().length;
    $('#clear-title').textContent = t(`清除这 ${count} 条已挂起链接？`,
      count === 1 ? 'Clear 1 deferred link?' : `Clear ${count} deferred links?`);
    confirm.showModal();
  };
  $('.keep-links').onclick = () => confirm.close();
  $('.confirm-clear').onclick = () => {
    confirm.close();
    for (const link of links) link.hidden = true;
    finish(t('已清除全部挂起的链接', 'All deferred links cleared'));
  };

  document.addEventListener('pointerdown', event => {
    if (!menu.hidden && !confirm.open && !demo.contains(event.target)) showMenu(false, false);
  });
  demo.addEventListener('focusout', event => {
    if (!menu.hidden && event.relatedTarget && !demo.contains(event.relatedTarget) &&
        !confirm.contains(event.relatedTarget)) showMenu(false, false);
  });
  return (event, digit) => {
    if (event.altKey || event.metaKey) return;
    const {target, key} = event;
    if (key === 'Escape') {
      if (!menu.hidden) showMenu(false);
      else if (current) cancel.click();
      else return;
    } else if (current && !event.shiftKey && digit && digit <= browsers.length) {
      browsers[digit - 1].click();
    } else if (key === 'ArrowUp' || key === 'ArrowDown') {
      const items = menu.hidden ? browsers : [...pending(), $('.clear-links')];
      const index = items.indexOf(target);
      if (index < 0) {
        if (target !== trigger || current) return;
        showMenu(true);
      } else {
        const step = key === 'ArrowDown' ? 1 : -1;
        items[(index + step + items.length) % items.length].focus({preventScroll: true});
      }
    } else return;
    event.preventDefault();
  };
}
const deferredDemo = $('.defer-demo');
const miniChooser = $('.mini-chooser');
const handleDeferredKey = setupDeferredDemo(deferredDemo, miniChooser);

const modes = document.querySelectorAll('.mode-buttons button');
const sampleChooser = $('.sample-chooser');
const sampleBrowser = $('.sample-browser');
const sampleReset = $('.sample-reset');
const sessionStatus = $('.session-status');
const sampleURL = $('.sample-url');
const sampleFull = $('#sample-full');
const sampleTip = $('#sample-tip');
let samplePinned = false;

function showFullURL(show) {
  sampleTip.hidden = show;
  sampleFull.hidden = !show;
  sampleURL.setAttribute('aria-expanded', String(show));
  sampleURL.setAttribute('aria-describedby', show ? sampleFull.id : sampleTip.id);
}
function releaseSampleURL() {
  if (!samplePinned && !sampleURL.matches(':hover')) showFullURL(false);
}
document.addEventListener('keyup', event => { if (event.key === 'Alt') releaseSampleURL(); });
window.addEventListener('blur', releaseSampleURL);
sampleURL.onclick = () => {
  samplePinned = !samplePinned;
  showFullURL(samplePinned);
};
sampleURL.onpointerenter = event => {
  if (event.pointerType === 'mouse') showFullURL(true);
};
sampleURL.onpointerleave = event => {
  if (!samplePinned && !event.altKey) showFullURL(false);
};

function showMode(priv) {
  samplePinned = false;
  showFullURL(false);
  sampleChooser.hidden = true;
  sampleBrowser.hidden = sampleReset.hidden = false;
  $('.mode-scene').classList.toggle('guest-view', priv);
  sessionStatus.textContent = priv
    ? t('已用 Chrome 的隐私窗口打开，未登录。',
      'Opened in a private Chrome window, signed out.')
    : t('已用 Chrome 打开，保持登录。',
      'Opened in Chrome, signed in.');
  sampleReset.focus({preventScroll: true});
}
modes[0].onclick = () => showMode(false);
modes[1].onclick = $('.glasses-label').onclick = () => showMode(true);
sampleReset.onclick = () => {
  sampleBrowser.hidden = sampleReset.hidden = true;
  sampleChooser.hidden = false;
  sessionStatus.textContent = '';
  sampleURL.focus({preventScroll: true});
};

const keyboard = $('.key-demo');
const caps = [...keyboard.querySelectorAll('.key-row button')];
const shiftKey = $('.shift-key');
const keyStatus = $('.key-feedback [role=status]');
const shiftArmed = () => shiftKey.getAttribute('aria-pressed') === 'true';
let lastStatus = keyStatus.textContent;
shiftKey.onclick = () => {
  const arm = !shiftArmed();
  shiftKey.setAttribute('aria-pressed', String(arm));
  keyStatus.textContent = arm ? t('再按一个数字，用隐私窗口打开', 'Now press a number to open a private window') : lastStatus;
};
function pressKey(index, shiftHeld) {
  const priv = shiftHeld || shiftArmed();
  shiftKey.setAttribute('aria-pressed', 'false');
  const name = caps[index].lastElementChild.textContent;
  caps.forEach((cap, i) => cap.setAttribute('aria-pressed', String(i === index)));
  lastStatus = priv && name === 'Safari'
    ? t('Safari 在 Eligo 中仅支持普通窗口。请试试 Chrome 或 Firefox。', 'Safari only supports normal windows in Eligo. Try Chrome or Firefox.')
    : name + ' · ' + (priv ? privateLabel : normalLabel);
  keyStatus.textContent = lastStatus;
}
caps.forEach((cap, i) => { cap.onclick = event => pressKey(i, event.shiftKey); });

function visible(element) {
  const box = element.getBoundingClientRect();
  return box.top < innerHeight && box.bottom > 0;
}
// 没有控件获得焦点时，只让靠近视口中心的可见演示响应数字键。
const keyRow = $('.key-row');
function nearestDemo() {
  let nearest = null;
  let distance = Infinity;
  for (const demo of [hub, miniChooser, keyRow]) {
    const {top, bottom} = demo.getBoundingClientRect();
    if (bottom <= 0 || top >= innerHeight) continue;
    const delta = Math.abs(top + bottom - innerHeight);
    if (delta < distance) {
      distance = delta;
      nearest = demo;
    }
  }
  return nearest;
}
document.addEventListener('keydown', event => {
  if (event.defaultPrevented || document.querySelector('dialog[open]') || event.repeat || event.ctrlKey) return;
  const {key, code} = event;
  const digit = /^(?:Digit|Numpad)[1-6]$/.test(code) ? Number(code.slice(-1)) : null;
  let target = event.target;
  // 用户滚走后，屏幕外的演示按钮仍可能持有焦点。方向键始终跟随实际焦点。
  if ((digit || key === 'Escape' || key === 'Alt') &&
      target.closest('.scene, .defer-demo, .sessions, .key-demo') && !visible(target)) {
    target = document.body;
  }
  if (key === 'Escape' && !sampleFull.hidden &&
      ($('.sessions').contains(target) || (target === document.body && visible(sampleURL)))) {
    samplePinned = false;
    showFullURL(false);
    return;
  }
  const nearby = target === document.body ? nearestDemo() : null;
  if (deferredDemo.contains(target) || (nearby === miniChooser && (key === 'Escape' || digit))) {
    handleDeferredKey(event, digit);
    return;
  }
  const inChooser = selected !== null && hub.contains(target);
  // Tab 先移动焦点，再滚动到控件。已聚焦的演示无需等待滚动结束。
  const inHero = inChooser || (selected !== null && (nearby === hub || (hero.contains(target) && visible(hub))));
  if (event.metaKey) {
    if (key === 'Enter' && inHero && (inChooser || target === document.body)) {
      event.preventDefault();
      openRule();
    }
    return;
  }
  if (key === 'Escape') {
    if (!url.hidden) {
      optionKey = false;
      address(false);
    } else if (inHero) {
      cancelLink();
    }
    return;
  }
  if (key === 'ArrowUp' || key === 'ArrowDown') {
    if (!inChooser) return;
    event.preventDefault();
    interrupt();
    address(false);
    const dir = key === 'ArrowUp' ? -1 : 1;
    const i = choices.indexOf(selected);
    highlight(choices[(i + dir + choices.length) % choices.length], false);
    selected.normal.focus({preventScroll: true});
    startHint();
    return;
  }
  if (key === 'Alt' && !sampleChooser.hidden && ($('.sessions').contains(target) || (target === document.body && visible(sampleURL) && !inHero))) {
    showFullURL(true);
    return;
  }
  if (key === 'Alt' && inHero && !pinned) {
    interrupt();
    optionKey = true;
    address(true);
    return;
  }
  if (event.altKey) return;
  if (digit) {
    const index = digit - 1;
    if (inHero && index < choices.length) {
      interrupt();
      const item = choices[index];
      choose(item, event.shiftKey);
      if (inChooser) {
        const button = event.shiftKey && item.privateButton ? item.privateButton : item.normal;
        button.focus({preventScroll: true});
      }
    } else if (keyboard.contains(target) || nearby === keyRow) {
      pressKey(index, event.shiftKey);
    }
  } else if (key === 'Enter' && target === document.body && inHero) {
    interrupt();
    choose(selected, event.shiftKey);
  }
});

const language = $('.language');
function syncLanguage() { language.hash = location.hash; }
syncLanguage();
window.addEventListener('hashchange', syncLanguage);

const footerWatch = new IntersectionObserver(entries => {
  if (entries.some(entry => entry.isIntersecting)) {
    document.body.classList.add('near-install');
    footerWatch.disconnect();
  }
}, {rootMargin: '450px'});
footerWatch.observe($('.installation'));

for (const control of document.querySelectorAll('button:disabled, select:disabled')) control.disabled = false;
const resize = new ResizeObserver(drawRoutes);
for (const node of [hub, flow, rail, $('.account-list'), ...choices.map(choice => choice.app)]) resize.observe(node);
window.addEventListener('resize', drawRoutes);
drawRoutes();
