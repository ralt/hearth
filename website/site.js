'use strict';

const scenes = {
  ship: { emblem: 'ember', kicker: 'FROM PUSH TO RUNNING', title: 'Something new\nis settling in.', description: 'Push your changes. Hearth builds your application, starts it, and checks that it’s ready.', rows: [['Git push', 'Received'], ['Application build', 'In progress'], ['Before going live', 'A health check']], footer: 'A small change. A new beginning.' },
  tend: { emblem: '◒', kicker: 'THE WHOLE PLACE IN VIEW', title: 'A little clarity\ngoes a long way.', description: 'Follow a deployment, read your application’s logs, or look at the processes behind it.', rows: [['Deployments', 'What changed'], ['Application logs', 'Read or download'], ['Running processes', 'A closer look']], footer: 'Less guesswork. More understanding.' },
  rest: { emblem: '☾', kicker: 'ON YOUR SCHEDULE', title: 'Some things can\nwait until four.', description: 'Give updates, rebuilds, and reboots their own quiet hours. The daytime is for your work.', rows: [['Maintenance window', '04:00–05:00'], ['The clock', 'Your timezone'], ['Missed the window?', 'Wait until tomorrow']], footer: 'Care for the place. Space for yourself.' }
};

const tabs = Array.from(document.querySelectorAll('[data-scene]'));
function selectScene(tab) {
  const scene = scenes[tab.dataset.scene];
  tabs.forEach(item => { item.setAttribute('aria-selected', String(item === tab)); item.tabIndex = item === tab ? 0 : -1; });
  document.getElementById('day-panel').setAttribute('aria-labelledby', tab.id);
  for (const key of ['kicker', 'description', 'footer']) document.getElementById(`scene-${key}`).textContent = scene[key];
  const emblem = document.getElementById('scene-emblem');
  if (scene.emblem === 'ember') {
    const flame = document.createElement('span');
    flame.className = 'ember-mark';
    emblem.replaceChildren(flame);
  } else emblem.textContent = scene.emblem;
  const title = document.getElementById('scene-title');
  title.replaceChildren();
  scene.title.split('\n').forEach((line, index) => { if (index) title.append(document.createElement('br')); title.append(document.createTextNode(line)); });
  ['one', 'two', 'three'].forEach((word, index) => { document.getElementById(`scene-row-${word}`).textContent = scene.rows[index][0]; document.getElementById(`scene-value-${word}`).textContent = scene.rows[index][1]; });
}
tabs.forEach((tab, index) => {
  tab.addEventListener('click', () => selectScene(tab));
  tab.addEventListener('keydown', event => {
    let target;
    if (event.key === 'ArrowDown') target = (index + 1) % tabs.length;
    if (event.key === 'ArrowUp') target = (index - 1 + tabs.length) % tabs.length;
    if (event.key === 'Home') target = 0;
    if (event.key === 'End') target = tabs.length - 1;
    if (target !== undefined) { event.preventDefault(); selectScene(tabs[target]); tabs[target].focus(); }
  });
});
