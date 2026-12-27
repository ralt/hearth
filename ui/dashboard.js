'use strict';
const $ = id => document.getElementById(id);
const escape = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const text = (id, value) => { if ($(id)) $(id).textContent = value; };
const number = (value, digits = 1) => value == null || !Number.isFinite(value) ? '—' : new Intl.NumberFormat(undefined, {maximumFractionDigits:digits}).format(value);
const percent = value => value == null ? '—' : `${number(value)}%`;
const bytes = value => { if (value == null || !Number.isFinite(value)) return '—'; const units=['B','KiB','MiB','GiB','TiB']; let i=0; while(Math.abs(value)>=1024 && i<units.length-1){value/=1024;i++;} return `${number(value, i ? 1 : 0)} ${units[i]}`; };
const rate = value => value == null ? '—' : `${bytes(value)}/s`;
const duration = seconds => { if(seconds == null) return '—'; if(seconds>=86400) return `${Math.floor(seconds/86400)}d ${Math.floor(seconds%86400/3600)}h`; if(seconds>=3600) return `${Math.floor(seconds/3600)}h ${Math.floor(seconds%3600/60)}m`; if(seconds>=60) return `${Math.floor(seconds/60)}m ${Math.floor(seconds%60)}s`; return `${Math.floor(seconds)}s`; };
const clock = seconds => new Date(seconds*1000).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit',second:'2-digit'});
const short = revision => revision ? revision.slice(0,8) : 'Not applied yet';
const command = args => (args || []).map(arg => /^[\w./:@=+-]+$/.test(arg) ? arg : JSON.stringify(arg)).join(' ');
const tag = value => `<span class="tag">${escape(value)}</span>`;
const tags = values => values?.length ? `<div class="tags">${values.map(tag).join('')}</div>` : '<span class="subtle">None declared</span>';
const row = (label, value) => `<dt>${escape(label)}</dt><dd>${value}</dd>`;
const detail = (label, value) => row(label, escape(value ?? 'Not declared'));
const code = value => `<code>${escape(value)}</code>`;
const phaseNames = {ready:'All settled',reconciling:'Looking after things',deferred:'Waiting for quiet hours',failed:'Needs a little care',preview:'Planning preview','waiting-for-first-push':'Waiting for a first push'};
const actionNames = {'offline-update':'Install updates offline','provision':'Provision service','configure-backup':'Schedule backups','retire-provider':'Retire managed service','configure-name':'Name the machine','configure-firewall':'Update network openings','protect-ssh':'Update SSH protection','configure-administrators':'Update administrator keys','upgrade-release':'Upgrade Debian','install-packages':'Install required packages',build:'Build application',activate:'Activate release','ensure-running':'Start service',retire:'Retire service','configure-routing':'Update public routes',reboot:'Reboot the machine'};
let state=null, history=[], range=900, declarationKey='', planKey='', commitsKey='', logToken=0, logLoaded=false, lastReceipt=0;

function serviceState(service) {
  const runtime=service.runtime || {}, value=runtime.state;
  if(value==='preview') return {label:'Not observed',tone:'neutral'};
  if(!service.run) return value==='static' ? service.webRuntime?.state==='active'?{label:'Static release',tone:''}:{label:'Web server unavailable',tone:'warning'} : {label:'Not applied',tone:'neutral'};
  if(value==='active' && runtime.substate==='running') return service.hostname && service.webRuntime?.state!=='active'?{label:'Proxy unavailable',tone:'warning'}:{label:'Running',tone:''};
  if(value==='failed') return {label:'Failed',tone:'error'};
  if(value==='activating' || value==='deactivating') return {label:value==='activating'?'Starting':'Stopping',tone:'warning'};
  if(value==='inactive') return {label:'Stopped',tone:'warning'};
  return {label:'Not observed',tone:'neutral'};
}
function badge(status) {return `<span class="status-pill ${status.tone}">${escape(status.label)}</span>`;}
function currentPage(){return location.hash.slice(1).split('/')[0] || 'overview';}
function navigate(){
  const requested=currentPage(), page=['overview','applications','machine','updates','changes','logs'].includes(requested)?requested:'overview';
  document.querySelectorAll('.page').forEach(section=>{section.hidden=section.id!==`page-${page}`;});
  document.querySelectorAll('[data-page]').forEach(link=>{if(link.dataset.page===page) link.setAttribute('aria-current','page'); else link.removeAttribute('aria-current');});
  text('page-title',page[0].toUpperCase()+page.slice(1));
  document.title=`${state?.name || 'Operations'} · ${page[0].toUpperCase()+page.slice(1)} · Hearth`;
  if(page==='logs' && !logLoaded && $('log-service').value) loadLogs();
}
window.addEventListener('hashchange', navigate);
function panel(title,subtitle,body,extra=''){return `<section class="panel ${extra}"><div class="panel-heading"><div><h2>${escape(title)}</h2><p>${escape(subtitle)}</p></div></div>${body}</section>`;}

function renderDeclarations(config){
  const services=config?.applications || [];
  $('overview-apps').classList.remove('empty');
  $('overview-apps').innerHTML=services.length?services.map(service=>`<a href="#applications" class="app-row"><span class="app-mark" aria-hidden="true">${escape(service.name[0].toUpperCase())}</span><div><strong>${escape(service.name)}</strong><small>${escape(service.hostname || (service.run?'Background service':'Static site'))}</small></div><span id="overview-status-${service.name}"></span></a>`).join(''):'<p class="empty">No applications declared yet. Add one in hearth.lisp and push.</p>';
  $('applications').innerHTML=services.length?services.map(service=>{
    const url=service.hostname?`${service.tls==='automatic'?'https':'http'}://${service.hostname}/`:null;
    const routes=service.locations.length?service.locations:service.hostname?[{path:'/',kind:'proxy',target:true}]:[];
    return `<article class="panel application-card"><header class="application-heading"><span class="app-mark" aria-hidden="true">${escape(service.name[0].toUpperCase())}</span><div><h2>${escape(service.name)}</h2><small>${url?`<a href="${escape(url)}" target="_blank" rel="noreferrer">${escape(service.hostname)} ↗</a>`:service.run?'Private service':'Static website'}</small></div><div class="service-metrics"><div><small>CPU</small><span id="service-cpu-${service.name}">—</span></div><div><small>Memory</small><span id="service-memory-${service.name}">—</span></div></div><span id="service-status-${service.name}"></span></header><div class="application-body"><div><h3>DECLARED IN GIT</h3><dl class="detail-list">${detail('Runs as',service.user)}${detail('Source directory',service.directory)}${row('Debian packages',tags(service.packages))}${detail('Persistent data',service.stateDirectory)}${row('Connects to',tags(service.connectsTo))}${row('Requires',tags(service.requires))}${row('Environment keys',tags(service.environment))}${detail('HTTP health port',service.port?`127.0.0.1:${service.port}`:'No HTTP check')}${detail('HTTPS',service.hostname?(service.tls==='automatic'?'Automatic certificates':'Explicitly off'):'No public hostname')}</dl></div><div><h3>BUILD & RUN</h3><dl class="detail-list">${row('Build',service.build.length?service.build.map(args=>`<code class="command">${escape(command(args))}</code>`).join(''):'<span class="subtle">No build commands</span>')}${row('Run',service.run?`<code class="command">${escape(command(service.run))}</code>`:'<span class="subtle">Served directly by Nginx</span>')}${detail('Systemd unit',service.unit || 'No application process')}${row('Observed user',`<span id="service-user-${service.name}">—</span>`)}${row('Observed directory',`<code id="service-directory-${service.name}">—</code>`)}${row('PID / restarts',`<span id="service-pid-${service.name}">—</span>`)}</dl></div>${routes.length?`<div class="application-routes"><h3>WEB LOCATIONS · NGINX PREFIXES</h3>${routes.map(route=>`<div class="location"><code>${escape(route.path)}</code><span>→</span>${route.kind==='root'?`<span>Static root <code>${escape(route.target)}</code> under <code>${escape(service.directory)}</code>; append the request URI</span>`:`<span>Proxy to <code>127.0.0.1:${service.port}</code></span>`}</div>`).join('')}</div>`:''}</div><footer class="application-foot"><a href="#logs" data-log-link="${escape(service.name)}">Read journal ↗</a><a href="/logs?service=${encodeURIComponent(service.name)}&amp;download=1">Download logs ↓</a></footer></article>`;
  }).join(''):'<div class="panel empty">No applications declared. Your applications can live alongside hearth.lisp in the same Git repository.</div>';
  document.querySelectorAll('[data-log-link]').forEach(link=>link.addEventListener('click',()=>{$('log-service').value=link.dataset.logLink;logLoaded=false;loadLogs();}));
  const selected=$('log-service').value;
  $('log-service').innerHTML=services.map(service=>`<option value="${escape(service.name)}">${escape(service.name)}${service.run?'':' · Nginx'}</option>`).join('');
  if(services.some(service=>service.name===selected)) $('log-service').value=selected;
  if(selected!==$('log-service').value){logLoaded=false;text('log-output','Choose an application to read its journal.');}
  updateLogLink();
  if(!config){$('machine-config').innerHTML=panel('Waiting for a first push.','No machine configuration has been loaded.','<p class="empty">The VM’s repository will describe the place.</p>');return;}
  const firewall=config.firewall, protection=config.protection, window=config.maintenance;
  const ruleTags=rules=>rules.length?`<div class="tags">${rules.map(rule=>tag(`${rule.host ? rule.host+' · ' : ''}${rule.protocol.toUpperCase()} ${rule.ports ? rule.ports.join(', ') : rule.port}`)).join('')}</div>`:'<span class="subtle">No rules declared</span>';
  $('machine-config').innerHTML=
    panel('A place of its own.','The desired machine, as declared in Git.',`<dl class="detail-list">${detail('Name',config.name || 'Preserve the bootstrap name')}${detail('Debian release',config.release)}${row('System packages',tags(config.packages))}${row('Managed services',tags(config.services.map(db=>db.name+' · '+db.type)))}${detail('Observed OS',state.os)}${detail('Hostname',state.hostname)}${detail('Kernel',state.kernel)}</dl>`)+
    panel('When the house is quiet.','Disruptive maintenance and reboots use this window.',`<dl class="detail-list">${detail('Hours',`${window.start}–${window.end}`)}${detail('Timezone',window.timezone)}${row('Window now','<span id="window-state"></span>')}${row('Next window','<span id="next-window"></span>')}</dl><p class="policy-note">Routine Debian updates and major upgrades share the same care. Hearth checks the window before starting an offline update.</p>`)+
    panel('Network access.','Applications can reach the destinations below. Root can connect out freely. Forwarding is denied.',`<div class="policy-columns"><div><p class="policy-title">Incoming</p>${ruleTags(firewall.incoming)}</div><div><p class="policy-title">Outgoing destinations</p>${ruleTags(firewall.outgoing)}</div></div><p class="policy-note">These are declarations, not a live firewall audit. Rules cover IPv4 and IPv6. Established replies, loopback, and essential network control remain allowed.</p>`)+
    panel('Everyday protection.','The SSH protection declared for this machine.',`<dl class="detail-list">${detail('Authentication','Public keys only')}${detail('Retry limit',`${protection.maxRetries} failures`)}${detail('Within',duration(protection.findTime))}${detail('Ban duration',duration(protection.banTime))}${detail('Git transport','Restricted git account')}${detail('Operations / Swank','Localhost, through an SSH tunnel')}</dl>`)+
    panel('The people with keys.','This list manages root SSH and Git access together.',config.administrators.length?config.administrators.map((key,index)=>`<article class="key-entry"><strong>Administrator ${index+1}</strong><code>${escape(key)}</code></article>`).join(''):'<p class="empty">No explicit list in this declaration. Keep the list bootstrap writes to manage access in Git.</p>','span-all')+
    panel('A public address.','Certificate settings declared for public websites.',`<dl class="detail-list">${detail('ACME contact',config.acmeEmail)}${detail('ACME directory',config.acmeDirectory)}</dl>`)+
    panel('The controller’s workshop.','The counters on this page are Lisp globals, available through Swank.',`<dl class="detail-list" id="controller-statistics"></dl><p class="policy-note">Inspect <code>hearth:*statistics*</code>, <code>hearth:*metrics-snapshot*</code>, and <code>hearth:*metrics-history*</code>. History and counters describe this controller process and reset when it restarts.</p>`);
}

function renderRuntime(config){
  const services=config?.applications || [];
  let running=0;
  services.forEach(service=>{const status=serviceState(service),runtime=service.runtime || {};
    if(['Running','Static release'].includes(status.label)) running++;
    for(const id of [`overview-status-${service.name}`,`service-status-${service.name}`]) if($(id)) $(id).innerHTML=badge(status);
    text(`service-cpu-${service.name}`,service.run?percent(runtime.cpu):'No process');
    text(`service-memory-${service.name}`,service.run?bytes(runtime.memory):'Shared Nginx');
    text(`service-user-${service.name}`,runtime.user || 'Not observed');
    text(`service-directory-${service.name}`,runtime.directory || 'Not observed');
    text(`service-pid-${service.name}`,runtime.pid?`${runtime.pid} / ${runtime.restarts ?? '—'}`:'Not observed');
  });
  text('app-count',services.length);text('services-summary',state.mode==='preview'?services.length:`${running} / ${services.length}`);
  text('services-caption',state.mode==='preview'?'Declared · runtime not observed':services.length?'Running processes or static releases':'Ready for a first application');
  if(config){const window=config.maintenance;
    text('maintenance-hours',`${window.start}–${window.end}`);text('maintenance-zone',window.timezone);
    text('window-state',window.open?'Open now':'Outside quiet hours');text('next-window',new Date(window.next).toLocaleString(undefined,{timeZone:window.timezone}));
    text('quiet-note',`${window.start}–${window.end} ${window.timezone}. ${window.open?'The maintenance window is open.':'Updates and reboots wait for this window.'}`);
  }
  const stats=state.statistics || {};
  if($('controller-statistics')) $('controller-statistics').innerHTML=detail('Observations',stats.observations ?? '—')+detail('Collection errors',stats['observation-errors'] ?? '—')+detail('HTTP requests',stats['http-requests'] ?? '—')+detail('Reconciliations',stats.reconciliations ?? '—')+detail('Failed reconciliations',stats['reconciliation-errors'] ?? '—')+detail('Last apply cycle',stats['last-reconciliation-seconds']==null?'Not observed':`${number(stats['last-reconciliation-seconds'],2)} seconds`);
}

let upgradeRowsKey='';
function updateDate(value){return value==null?'Not recorded':new Date(value*1000).toLocaleString(undefined,{timeZone:state.configuration?.maintenance.timezone || 'UTC',month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'});}
function renderUpgradeRows(){
  const cache=state?.updates?.cache,filter=$('package-filter').value.toLowerCase();
  const candidates=cache?.upgrades?.filter(item=>item.name.toLowerCase().includes(filter));
  $('package-upgrades').innerHTML=candidates?.length?candidates.map(item=>`<tr><td><strong>${escape(item.name)}</strong></td><td><code>${escape(item.installed || 'Not installed')}</code></td><td><code>${escape(item.candidate)}</code></td><td>${item.security?'<span class="tag">Security archive</span>':escape(item.origin || 'APT cache')}</td></tr>`).join(''):`<tr><td colspan="4" class="empty">${cache?.upgrades?filter?'No package names match.':'No upgrades in this cached normal-upgrade simulation.':'Waiting for a package-cache observation.'}</td></tr>`;
}
function renderUpdates(){
  const updates=state.updates;if(!updates)return;
  const cache=updates.cache,known=Array.isArray(cache?.upgrades),count=known?cache.upgrades.length:null;
  text('upgrade-count',count ?? '—');text('package-cache-time',cache?.observedAt?`Cache view read ${updateDate(cache.observedAt)}`:'Reading existing APT indexes');
  text('last-package-check',updateDate(updates.lastCheck));
  text('next-package-check',updates.nextCheck==null?'No window declared':updates.nextCheck<=state.time?'Eligible now':updateDate(updates.nextCheck));
  text('update-timezone',state.configuration?.maintenance.timezone || 'No maintenance policy observed');
  text('reboot-state',updates.rebootPending?'Pending':'Not requested');
  text('reboot-window',updates.rebootPending?`Eligible ${updateDate(updates.nextRebootWindow)}`:'No pending reboot recorded');
  text('updates-state',cache?.error?'Cache check needs attention':!known?'Reading the local cache':count?`${count} cached upgrade${count===1?'':'s'} waiting`:'No cached upgrades');
  $('updates-state').className=`status-pill ${cache?.error?'error':!known?'neutral':count?'warning':''}`;
  $('package-error').hidden=!cache?.error;text('package-error',cache?.error || '');
  text('package-notice','This is a read-only view of cached package indexes. Opening it does not refresh repositories or install anything. Scheduled checks run in your maintenance window, at most once per 24 hours. Upgrades install during a dedicated offline boot.');
  text('package-holds',known?`${cache.held?.length?`Held packages: ${cache.held.join(', ')}.`:'No package holds recorded.'} ${cache.deferredCount?`${cache.deferredCount} packages kept back by a normal upgrade${cache.keptBack?.length?`: ${cache.keptBack.join(', ')}`:''}.`:''} Candidates reflect existing indexes, not a new repository refresh.`:'No successful cache observation yet.');
  const key=JSON.stringify(cache?.upgrades);
  if(key!==upgradeRowsKey){upgradeRowsKey=key;renderUpgradeRows();}
  const operation=updates.operation;
  $('package-operation').innerHTML=detail('Installed Debian',cache?.release || 'Reading…')+detail('Target Debian',state.configuration?.release)+detail('Installed packages',cache?.installedCount ?? 'Not observed')+detail('Last index refresh',updateDate(updates.lastIndexRefresh))+detail('Last upgrade run',updateDate(updates.lastUpgrade))+detail('Recorded command',operation?.command || 'Not recorded')+detail('Recorded status',operation?.status || 'Not recorded')+detail('Started',updateDate(operation?.started))+detail('Finished',updateDate(operation?.finished))+(operation?.error?detail('Error',operation.error):'')+(updates.rebootPackages?.length?detail('Reboot markers',updates.rebootPackages.join(', ')):'');
  const transaction=cache?.lastTransaction;
  $('package-history').className='package-history';
  $('package-history').innerHTML=transaction?`<dl class="detail-list">${detail('Started',transaction.started)}${detail('Finished',transaction.finished)}</dl><details><summary>Package changes</summary>${['upgrade','install','remove','purge'].filter(kind=>transaction[kind]).map(kind=>`<p><strong>${escape(kind[0].toUpperCase()+kind.slice(1))}</strong><br><code>${escape(transaction[kind])}</code></p>`).join('') || '<p>No package changes listed.</p>'}</details>`:'<p class="empty">No completed transaction in the current APT history log.</p>';
}
$('package-filter').addEventListener('input',renderUpgradeRows);

function renderChanges(){
  const phase=phaseNames[state.phase] || state.phase.replaceAll('-',' '), changes=state.changes || [];
  const unhealthy=state.mode==='managed' && state.configuration?.applications.some(service=>['error','warning'].includes(serviceState(service).tone));
  const tone=state.phase==='failed'?'error':state.phase==='ready' && !unhealthy?'':state.mode==='preview'?'neutral':'warning';
  $('overall-state').className=`status-pill ${tone}`;text('overall-state',state.phase==='ready' && unhealthy?'A service needs care':phase);
  text('active-revision',short(state.activeRevision));text('revision-caption',state.mode==='preview'?'No deployment in preview':state.activeRevision===state.desiredRevision && state.activeRevision?'Matches the desired commit':'Desired state has not settled yet');
  text('change-count',changes.length);
  const key=JSON.stringify([state.phase,state.activeRevision,state.desiredRevision,changes,state.blockers,state.error]);
  if(key!==planKey){planKey=key;
    $('deployment').innerHTML=panel('One commit at a time.','Git acceptance and deployment success are separate states.',`<div class="deployment-strip"><div><span class="label">LATEST OPERATION</span><strong>${escape(phase)}</strong></div><div><span class="label">DESIRED COMMIT</span><strong><code>${escape(short(state.desiredRevision))}</code></strong></div><div><span class="label">LAST APPLIED</span><strong><code>${escape(short(state.activeRevision))}</code></strong></div></div>${state.error?`<p class="error-box">${escape(state.error)}</p>`:''}`);
    $('change-plan').innerHTML=(state.blockers || []).map(blocker=>`<p class="error-box">${escape(blocker)}</p>`).join('')+(changes.length?changes.map((action,index)=>`<article class="plan-row"><span class="step-icon">${index+1}</span><div><strong>${escape(actionNames[action.kind] || action.kind.replaceAll('-',' '))}</strong><small>${escape(action.target)}</small></div>${action.deferred?'<span class="status-pill warning">Waiting for quiet hours</span>':''}</article>`).join(''):`<p class="empty">${state.mode==='preview'?'No changes in this plan.':'Nothing waiting in the current plan. A quiet place is a good place.'}</p>`);
  }
  const commitKey=JSON.stringify(state.commits);
  if(commitKey!==commitsKey){commitsKey=commitKey;$('commits').innerHTML=state.commits?.length?state.commits.map(commit=>`<article class="commit-row"><code>${escape(commit.revision)}</code><div><strong>${escape(commit.message)}</strong><small>${escape(commit.author)}</small></div><time datetime="${escape(commit.time)}">${escape(new Date(commit.time).toLocaleString())}</time></article>`).join(''):'<p class="empty">No repository history observed in this session.</p>';}
}

function drawChart(id,series,format,maximum){
  const container=$(`chart-${id}`), selected=history.filter(sample=>sample.time>=(history.at(-1)?.time || 0)-range);
  const finite=selected.flatMap(sample=>series.map(line=>line.value(sample))).filter(value=>value!=null && Number.isFinite(value));
  if(!finite.length){container.innerHTML='<div class="chart-empty">Collecting the first interval…</div>';return;}
  const width=520,height=155,left=39,right=8,top=12,bottom=25,plotWidth=width-left-right,plotHeight=height-top-bottom;
  const start=selected[0].time,end=Math.max(start+1,selected.at(-1).time),max=maximum || Math.max(...finite)*1.15 || 1;
  const x=time=>left+(time-start)/(end-start)*plotWidth,y=value=>top+plotHeight-Math.max(0,Math.min(max,value))/max*plotHeight;
  let content=`<svg viewBox="0 0 ${width} ${height}" role="img" aria-label="${escape(id)} over ${escape(duration(end-start))}. Latest ${escape(format(series[0].value(selected.at(-1))))}.">`;
  for(let i=0;i<3;i++){const value=max*i/2,yy=y(value);content+=`<line class="grid-line" x1="${left}" x2="${width-right}" y1="${yy}" y2="${yy}"/><text x="${left-7}" y="${yy+3}" text-anchor="end">${escape(format(value).replace('/s',''))}</text>`;}
  content+=`<text x="${left}" y="${height-3}">${escape(clock(start))}</text><text x="${width-right}" y="${height-3}" text-anchor="end">${escape(clock(end))}</text>`;
  series.forEach((line,lineIndex)=>{let path='',segment='',last=null;
    selected.forEach(sample=>{const value=line.value(sample);if(value==null || !Number.isFinite(value)){last=null;return;} const xx=x(sample.time),yy=y(value),move=last==null || sample.time-last>state.interval*3;path+=`${move?'M':'L'}${xx.toFixed(2)},${yy.toFixed(2)} `;last=sample.time;segment=`<circle cx="${xx}" cy="${yy}" r="2" fill="${line.color}"/>`;});
    if(lineIndex===0 && selected.length>1){let chunks=path.trim().split('M').filter(Boolean);chunks.forEach(chunk=>{const points=chunk.trim().split(/[ML ]+/).filter(Boolean);if(points.length){content+=`<path d="M${chunk} L${points.at(-1).split(',')[0]},${y(0)} L${points[0].split(',')[0]},${y(0)} Z" fill="${line.color}" opacity=".07"/>`;}});}
    content+=`<path class="trace" d="${path}" stroke="${line.color}"/>${selected.length<2?segment:''}`;
  });
  content+=`<line class="cursor" x1="0" x2="0" y1="${top}" y2="${height-bottom}" visibility="hidden"/><rect class="hit-area" x="${left}" y="0" width="${plotWidth}" height="${height-bottom}"/></svg><div class="chart-tooltip" hidden></div>`;
  container.innerHTML=content;
  const svg=container.querySelector('svg'), hit=container.querySelector('.hit-area'), cursor=container.querySelector('.cursor'), tip=container.querySelector('.chart-tooltip');
  hit.addEventListener('pointermove',event=>{const bounds=svg.getBoundingClientRect(),position=(event.clientX-bounds.left)/bounds.width*width,time=start+(position-left)/plotWidth*(end-start);const sample=selected.reduce((best,item)=>Math.abs(item.time-time)<Math.abs(best.time-time)?item:best,selected[0]);const xx=x(sample.time);cursor.setAttribute('x1',xx);cursor.setAttribute('x2',xx);cursor.setAttribute('visibility','visible');tip.hidden=false;tip.innerHTML=`<strong>${escape(clock(sample.time))}</strong>${series.map(line=>`${escape(line.name)}: ${escape(format(line.value(sample)))}`).join('<br>')}`;});
  hit.addEventListener('pointerleave',()=>{cursor.setAttribute('visibility','hidden');tip.hidden=true;});
}
function renderActivity(){
  const activity=state.activity,sample=activity?.sample;
  if(!sample) return;
  text('uptime',duration(activity.uptime));text('metric-cpu',percent(sample.cpu));
  text('metric-memory',sample.memoryTotal?percent(sample.memory/sample.memoryTotal*100):'—');
  text('metric-network',sample.received==null?'—':`${rate(sample.received)} ↓`);
  text('metric-disk',sample.diskRead==null?'—':`${rate(sample.diskRead)} read`);
  text('cpu-note',`${activity.cores} cores · load ${sample.load.map(value=>number(value,2)).join(' / ')}`);
  text('memory-note',`${bytes(sample.memory)} of ${bytes(sample.memoryTotal)} · swap ${bytes(sample.swap)} of ${bytes(sample.swapTotal)}`);
  const actual=history.length>1?duration(history.at(-1).time-history[0].time):'A first observation';
  text('history-caption',`${actual} of history · every ${state.interval}s · up to ${duration(state.retention)} in memory`);
  const green='#5e8b6a',amber='#c39455';
  drawChart('cpu',[{name:'CPU',value:s=>s.cpu,color:green}],percent,100);
  drawChart('memory',[{name:'Used',value:s=>s.memoryTotal?s.memory/s.memoryTotal*100:null,color:green}],percent,100);
  drawChart('network',[{name:'Received',value:s=>s.received,color:green},{name:'Sent',value:s=>s.sent,color:amber}],rate);
  drawChart('disk',[{name:'Read',value:s=>s.diskRead,color:green},{name:'Written',value:s=>s.diskWrite,color:amber}],rate);
  $('network-note').title=`Non-loopback interfaces: ${activity.interfaces.join(', ') || 'none'}`;
  $('disk-note').title=`Whole devices (partitions excluded): ${activity.devices.join(', ') || 'none'}`;
  $('disk-space').classList.remove('empty');
  $('disk-space').innerHTML=activity.disks.length?activity.disks.map(disk=>`<article><header><code>${escape(disk.mount)}</code><span>${percent(disk.total?disk.used/disk.total*100:0)} used</span></header><meter min="0" max="${disk.total}" value="${disk.used}" aria-label="Space used on ${escape(disk.mount)}"></meter><small>${escape(bytes(disk.available))} available · ${escape(bytes(disk.total))} total</small></article>`).join(''):'<p class="empty">Storage measurements are unavailable.</p>';
  text('process-caption',`${activity.processCount} processes observed · top 12 by CPU, then memory`);
  $('processes').innerHTML=activity.processes.length?activity.processes.map(process=>`<tr><td>${escape(process.name)}</td><td><code>${process.pid}</code></td><td>${percent(process.cpu)}</td><td>${bytes(process.memory)}</td></tr>`).join(''):'<tr><td colspan="4" class="empty">No process measurements available.</td></tr>';
}
function receive(event){
  try{
    const next=JSON.parse(event.data);if(state && state.epoch!==next.epoch)history=[];state=next;lastReceipt=Date.now();
    if(Array.isArray(next.history)) history=next.history.filter(Boolean);
    else if(next.activity?.sample){const sample=next.activity.sample;if(history.at(-1)?.time!==sample.time) history.push(sample);}
    history=history.filter(sample=>sample.time>next.time-next.retention).slice(-next.capacity);
    const config=next.configuration;
    text('machine-name',next.name);text('breadcrumb',next.name);text('version',`Hearth ${next.version} · local workshop`);
    text('machine-caption',`${next.os} · ${next.hostname} · ${next.mode==='managed'?'A dedicated home for your applications':'Read-only planning preview'}`);
    const declaration=JSON.stringify(config && {...config,maintenance:{start:config.maintenance.start,end:config.maintenance.end,timezone:config.maintenance.timezone},applications:config.applications.map(({runtime,release,...service})=>service)});
    if(declaration!==declarationKey){declarationKey=declaration;renderDeclarations(config);}
    renderRuntime(config);renderUpdates();renderChanges();renderActivity();navigate();
    const notices=[];
    if(next.mode==='preview') notices.push('Planning preview. Graphs show this computer’s actual activity; declared applications are not observed or deployed here.');
    if(next.metricsError) notices.push(`Observation interrupted: ${next.metricsError}. Last good measurements remain visible.`);
    if(next.activity?.runtime?.error) notices.push(`Service observation unavailable: ${next.activity.runtime.error}`);
    $('notice').hidden=!notices.length;text('notice',notices.join(' '));
    $('error').hidden=!next.error;text('error',next.error || '');
    $('connection').className='connection live';$('connection').querySelector('span').textContent='Live observations';
    text('updated',`Last observed ${next.activity?.sample?clock(next.activity.sample.time):'—'} · local to this machine`);
  }catch(error){console.error('Hearth observation error',error);$('connection').className='connection offline';$('connection').querySelector('span').textContent='Could not read observation';}
}
function updateLogLink(){const name=$('log-service').value;$('download-logs').href=name?`/logs?service=${encodeURIComponent(name)}&download=1`:'#logs';}
async function loadLogs(){
  const name=$('log-service').value,token=++logToken;if(!name)return;
  logLoaded=true;updateLogLink();$('refresh-logs').disabled=true;text('log-caption',`Reading ${name}…`);
  try{const response=await fetch(`/logs?service=${encodeURIComponent(name)}`,{cache:'no-store'});if(!response.ok)throw new Error(`Journal request returned ${response.status}`);const output=await response.text();if(token!==logToken)return;text('log-output',output || 'No journal entries for this service yet.');text('log-caption',`${name} · latest 1,000 entries · read at ${new Date().toLocaleTimeString()}${state?.configuration?.applications.find(service=>service.name===name)?.run?'':' · shared Nginx service journal'}`);}
  catch(error){if(token===logToken){text('log-output',`Could not read the journal: ${error.message}`);text('log-caption','The journal is unavailable. Try again when the service is ready.');}}
  finally{if(token===logToken)$('refresh-logs').disabled=false;}
}
$('refresh-logs').addEventListener('click',loadLogs);$('log-service').addEventListener('change',()=>{logLoaded=false;loadLogs();});
document.querySelectorAll('[data-range]').forEach(button=>button.addEventListener('click',()=>{range=Number(button.dataset.range);document.querySelectorAll('[data-range]').forEach(item=>item.setAttribute('aria-pressed',String(item===button)));if(state)renderActivity();}));
let events,reconnectTimer,reconnectDelay=1000;
function connectEvents(){
  clearTimeout(reconnectTimer);events?.close();
  const source=new EventSource('/events');events=source;source.addEventListener('snapshot',receive);source.addEventListener('update',receive);
  source.onopen=()=>{if(events===source)reconnectDelay=1000;};
  source.onerror=()=>{
    if(events!==source)return;
    $('connection').className='connection offline';$('connection').querySelector('span').textContent=lastReceipt?'Connection lost · reconnecting':'Connecting to the machine…';
    // EventSource retries interrupted streams itself, but fatal responses can
    // leave it CLOSED. Retry that connection with backoff; never poll metrics.
    if(source.readyState===EventSource.CLOSED){clearTimeout(reconnectTimer);reconnectTimer=setTimeout(connectEvents,reconnectDelay);reconnectDelay=Math.min(reconnectDelay*2,30000);}
  };
}
window.addEventListener('pagehide',()=>{clearTimeout(reconnectTimer);events?.close();});
window.addEventListener('pageshow',event=>{if(event.persisted)connectEvents();});
window.addEventListener('online',connectEvents);
connectEvents();navigate();
