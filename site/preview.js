// Heat ramp mirrors the native dark-slate → peach → cream palette.
function heatColor(t){
  var stops=[[0,[34,34,46]],[.55,[250,179,135]],[1,[255,245,235]]];
  t=Math.max(0,Math.min(1,t));
  for(var i=1;i<stops.length;i++){ if(t<=stops[i][0]){
    var a=stops[i-1],b=stops[i],f=(t-a[0])/(b[0]-a[0]);
    var c=[0,1,2].map(function(j){return Math.round(a[1][j]+(b[1][j]-a[1][j])*f)});
    return 'rgb('+c[0]+','+c[1]+','+c[2]+')';
  }}
  return 'rgb(255,247,240)';
}
// ── real MacBook keyboard board ──────────────────────────
// row = {fn?:true, keys:[[label, widthUnits, heat] | '↑↓' arrow-stack marker]}
// widths tuned so every row is the same total px width (unit*--ku + gaps*--kg).
// 14 keys/13 gaps rows → 14.6u; letter rows shrink their edge mods; space widens to fill.
var MAC_LAYOUT=[
  {fn:true,keys:[['esc',1.5,.15],['F1',1,.05],['F2',1,.04],['F3',1,.02],['F4',1,.06],['F5',1,.05],['F6',1,.04],['F7',1,.05],['F8',1,.06],['F9',1,.04],['F10',1,.05],['F11',1,.35],['F12',1,.3],['⏻',1.1,.02]]},
  {keys:[['`',1,.12],['1',1,.34],['2',1,.3],['3',1,.32],['4',1,.26],['5',1,.24],['6',1,.22],['7',1,.26],['8',1,.3],['9',1,.28],['0',1,.36],['–',1,.16],['=',1,.14],['⌫',1.6,.95]]},
  {keys:[['⇥',1.3,.3],['Q',1,.5],['W',1,.62],['E',1,.98],['R',1,.78],['T',1,.82],['Y',1,.5],['U',1,.62],['I',1,.76],['O',1,.72],['P',1,.54],['[',1,.14],[']',1,.12],['\\',1.3,.18]]},
  {keys:[['⇪',1.55,.2],['A',1,.86],['S',1,.72],['D',1,.66],['F',1,.5],['G',1,.46],['H',1,.56],['J',1,.36],['K',1,.4],['L',1,.56],[';',1,.22],["'",1,.16],['⏎',2.05,.72]]},
  {keys:[['⇧',2.2,.62],['Z',1,.3],['X',1,.3],['C',1,.54],['V',1,.9],['B',1,.4],['N',1,.62],['M',1,.54],[',',1,.28],['.',1,.32],['/',1,.18],['⇧',2.4,.5]]},
  {keys:[['fn',1,.24],['⌃',1,.2],['⌥',1,.28],['⌘',1.25,.7],['␣',5.1,.99],['⌘',1.25,.5],['⌥',1,.18],['←',1,.3],['↑↓',1,.24],['→',1,.28]]}
];
function buildMacBoard(host){
  if(!host) return;
  host.innerHTML='';
  MAC_LAYOUT.forEach(function(row){
    var rEl=document.createElement('div'); rEl.className='macrow';
    row.keys.forEach(function(k){
      if(k==='↑↓'){ k=['↑↓',1,.25]; }
      var lbl=k[0],w=k[1],t=k[2];
      var key=document.createElement('div');
      key.dataset.key=lbl;key.dataset.heat=t;
      key.className='mk'+(row.fn?' fnrow':'');
      key.style.width='calc(var(--ku) * '+w+' + var(--kg) * '+(w-1)+')';
      if(lbl==='↑↓'){
        key.className+=' arrowcol';
        var st=document.createElement('div'); st.className='astack';
        [['↑',.28],['↓',.22]].forEach(function(a){
          var h=document.createElement('div'); h.className='ahalf'; h.textContent=a[0];
          h.style.background=heatColor(a[1]); h.style.color=a[1]>.5?'#2a2018':'rgba(255,255,255,.8)';
          st.appendChild(h);
        });
        key.appendChild(st);
      } else {
        key.style.background=heatColor(t);
        key.style.color=t>.5?'#2a2018':'rgba(255,255,255,.82)';
        var s=document.createElement('span'); s.textContent=lbl; key.appendChild(s);
      }
      rEl.appendChild(key);
    });
    host.appendChild(rEl);
  });
}
buildMacBoard(document.getElementById('fullboard'));

// ── typing-by-hour bars (mauve = time domain) ────────────
function buildHourBars(host){
  if(!host) return; host.innerHTML='';
  // a plausible day: quiet night, ramp through morning, peak early afternoon, taper evening
  var vals=[3,2,1,1,1,2,6,14,28,40,52,58,62,70,88,74,66,58,50,44,30,20,12,6];
  var max=Math.max.apply(null,vals), peak=vals.indexOf(max);
  vals.forEach(function(v,i){
    var b=document.createElement('div'); b.className='hb'+(i===peak?' peak':'');
    b.style.height=Math.max(2,Math.round(v/max*100))+'%'; host.appendChild(b);
  });
}
buildHourBars(document.getElementById('hourbars'));
buildMacBoard(document.getElementById('heroBoard'));
buildHourBars(document.getElementById('heroHours'));

// All web capture is scoped to #practiceInput, active only in web mode.
(function(){
  'use strict';
  var host=document.getElementById('demo');if(!host)return;
  var d={{DEMO_LABELS}}, stats=RuaKeyDemoStats, web=stats.create();
  var mode='sample',running=true,range='today',page='dashboard';
  var motion=RuaKeyDemoMotion.create(host);
  var elapsed=0,clockStart=null,composing=false,finished=false;
  var input=document.getElementById('practiceInput'),practice=document.getElementById('typingPractice');
  var reference=document.getElementById('practiceReference').textContent,referenceChars=Array.from(reference);
  var prompt=document.getElementById('practicePrompt'),status=document.getElementById('practiceStatus');
  var practiceViewport=document.getElementById('practiceViewport'),photo=document.getElementById('practicePhoto');
  var characterNodes=[],lastValue=null,lastCursor=-1,lastFinished=null,scrollFrame=null;
  // Keep the long passage in stable word groups: natural wrapping, no per-key DOM rebuild.
  reference.split(/(\s+)/).forEach(function(part){
    var group=document.createElement('span');group.className=/^\s+$/.test(part)?'practice-space':'practice-word';
    Array.from(part).forEach(function(char){var span=document.createElement('span');span.textContent=char;characterNodes.push(span);group.appendChild(span);});
    prompt.appendChild(group);
  });
  var endCaret=document.createElement('span');endCaret.textContent='\u200b';prompt.appendChild(endCaret);
  var nav=[].slice.call(host.querySelectorAll('.wm-nav a')),pages=[].slice.call(host.querySelectorAll('.wpage'));
  var keys=[].slice.call(host.querySelectorAll('#heroBoard .mk')),toggle=document.getElementById('demoToggle');
  var initialLayout=document.getElementById('layoutLabel').textContent;
  var labels=[].slice.call(host.querySelectorAll('[data-web-label]'));labels.forEach(function(el){el.dataset.sampleLabel=el.textContent;});
  var seedHours=[35,18,8,2,0,0,38,90,280,520,760,920,510,710,1080,1240,1020,980,1130,820,740,630,510,379];
  var seedWeek=[58,70,49,90,63,72,80],seedMonth=[70,55,80,30,20,55,85,62,98,60,36,70,89,75,60,90,40,40,72,89,68,60,87,73,55,45,60,78,88,85];
  var cats=['letters','digits','spaces','deletes','modifiers','other'];
  var catColors=['var(--cat1)','var(--cat2)','var(--cat3)','var(--cat4)','var(--cat5)','var(--catOther)'];
  var keyCodes={'esc':['Escape'],'⌫':['Backspace','Delete'],'⇥':['Tab'],'⇪':['CapsLock'],'⏎':['Enter','NumpadEnter'],'⇧':['ShiftLeft','ShiftRight'],'⌃':['ControlLeft','ControlRight'],'⌥':['AltLeft','AltRight'],'⌘':['MetaLeft','MetaRight'],'␣':['Space'],'←':['ArrowLeft'],'↑↓':['ArrowUp','ArrowDown'],'→':['ArrowRight'],'`':['Backquote'],'–':['Minus'],'=':['Equal'],'[':['BracketLeft'],']':['BracketRight'],'\\':['Backslash'],';':['Semicolon'],"'":['Quote'],',':['Comma'],'.':['Period'],'/':['Slash']};
  var modifierSides={};
  keys.forEach(function(key){var label=key.dataset.key;key.codes=keyCodes[label]||(/^[A-Z]$/.test(label)?['Key'+label]:/^\d$/.test(label)?['Digit'+label]:/^F\d+$/.test(label)?[label]:[]);if(['⇧','⌥','⌘'].includes(label)){var side=modifierSides[label]||0;key.codes=[key.codes[side]];modifierSides[label]=side+1;}});
  function format(n){return n.toLocaleString(document.documentElement.lang);}
  function time(ms){var seconds=Math.floor(ms/1000);return Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0');}
  function activeMs(){return elapsed+(clockStart===null?0:performance.now()-clockStart);}
  function stopClock(){if(clockStart!==null){elapsed+=performance.now()-clockStart;clockStart=null;}}
  function startClock(){if(clockStart===null&&mode==='web'&&running&&!finished&&input===document.activeElement)clockStart=performance.now();}
  function bars(el,values){
    var max=Math.max(1,...values);el.replaceChildren();
    values.forEach(function(value){var bar=document.createElement('i');bar.style.height=(value/max*100)+'%';el.appendChild(bar);});
  }
  function text(parent,tag,value,className){var el=document.createElement(tag);el.textContent=value;if(className)el.className=className;parent.appendChild(el);return el;}
  function renderWebPages(){
    pages.forEach(function(panel){
      var target=panel.querySelector('.web-content');if(!target||panel.dataset.page!==page)return;target.replaceChildren();
      var key=panel.dataset.page;
      if(key==='records'){
        text(target,'div',d.session,'wm-sec');var grid=document.createElement('div');grid.className='rec-grid';target.appendChild(grid);
        [[d.keystrokes,format(web.total)],[d.peak,format(web.peak)],[d.deletes,format(web.deletes)]].forEach(function(row){var card=document.createElement('div');card.className='rec';text(card,'div',row[0],'k');text(card,'div',row[1],'v');grid.appendChild(card);});
      }else if(key==='rhythm'){
        text(target,'div',d.hourly,'wm-sec');var chart=document.createElement('div');chart.className='activity-bars';chart.setAttribute('aria-hidden','true');target.appendChild(chart);bars(chart,web.hours);
        var axis=document.createElement('div');axis.className='houraxis';['00','06','12','18','23'].forEach(function(label){text(axis,'span',label);});target.appendChild(axis);
      }else if(key==='apps'||key==='keyboards'){
        var card=document.createElement('div');card.className='panel-sm';text(card,'div',d.browser,'ph');text(card,'div',format(web.total),'session-readout');target.appendChild(card);
        text(target,'p',d[key==='apps'?'appsHint':'keyboardHint'],'web-note');
      }else{
        var empty=document.createElement('div');empty.className='empty-feature';text(empty,'b',d.nativeFeature);text(empty,'p',d[key==='mouse'?'mouseHint':'fingerprintHint']);target.appendChild(empty);
      }
    });
  }
  function animatePage(instant){motion.enter(pages.find(function(panel){return panel.dataset.page===page;}),instant);}
  function show(key,instant){
    motion.finish();page=key;nav.forEach(function(link){var selected=link.dataset.page===key;link.classList.toggle('active',selected);link.setAttribute('aria-selected',String(selected));link.tabIndex=selected?0:-1;});
    pages.forEach(function(panel){panel.hidden=panel.dataset.page!==key;});
    document.getElementById('pgTitle').textContent=nav.find(function(link){return link.dataset.page===key;}).textContent.trim();
    host.querySelector('.wm-pages').scrollTop=0;if(mode==='web')renderWebPages();animatePage(instant);
  }
  nav.forEach(function(link,index){
    link.addEventListener('click',function(event){event.preventDefault();show(link.dataset.page,event.detail===0);});
    link.addEventListener('keydown',function(event){
      var next;
      if(event.key==='ArrowRight'||event.key==='ArrowDown')next=(index+1)%nav.length;
      if(event.key==='ArrowLeft'||event.key==='ArrowUp')next=(index+nav.length-1)%nav.length;
      if(event.key==='Home')next=0;if(event.key==='End')next=nav.length-1;
      if(next!==undefined){event.preventDefault();show(nav[next].dataset.page,true);nav[next].focus();}
      if(event.key===' '){event.preventDefault();show(link.dataset.page,true);}
    });
  });
  function paintKeys(){
    var max=Math.max(1,...Object.values(web.keys));
    keys.forEach(function(key){
      var count=mode==='web'?key.codes.reduce(function(sum,code){return sum+(web.keys[code]||0);},0):0;
      var heat=mode==='web'?(count/max):Number(key.dataset.heat);
      key.style.background=heatColor(heat);key.style.color=heat>.45?'#241d24':'#CDD6F4';
      key.title=(key.dataset.key==='␣'?'Space':key.dataset.key)+(mode==='web'?' · '+count:'');
      key.querySelectorAll('.ahalf').forEach(function(half){half.style.background='transparent';half.style.color='inherit';});
    });
  }
  function render(){
    motion.finish();
    var live=mode==='web',now=Date.now(),rate=live?(running?stats.kpm(web,now):0):(running?62:0);
    host.dataset.source=mode;
    document.querySelectorAll('[data-source]').forEach(function(button){if(button.tagName==='BUTTON')button.setAttribute('aria-pressed',String(button.dataset.source===mode));});
    practice.hidden=!live;input.readOnly=!running||finished||!live;
    document.getElementById('layoutLabel').textContent=live?d.webLayout:initialLayout;
    document.getElementById('demoPeriod').textContent=live?d.session:document.getElementById('demoPeriod').dataset[range];
    document.getElementById('demoTotal').textContent=format(live?web.total:(range==='today'?12480:78428));
    host.querySelector('[data-stat="seven"]').textContent=format(live?Object.keys(web.keys).length:78428);
    host.querySelector('[data-stat="thirty"]').textContent=live?time(activeMs()):format(328104);
    document.getElementById('kpm').textContent=format(rate);
    document.getElementById('peakKpm').textContent=format(live?web.peak:Math.max(148,rate));
    document.getElementById('deleteRate').textContent=live?(web.total?(web.deletes/web.total*100).toFixed(1):'0.0')+'%':'7.2%';
    toggle.setAttribute('aria-checked',String(running));toggle.querySelector('.demo-status').textContent=running?toggle.dataset.on:toggle.dataset.off;
    host.querySelectorAll('[data-range]').forEach(function(button){var active=button.dataset.range===range;button.classList.toggle('on',active);button.setAttribute('aria-pressed',String(active));});
    labels.forEach(function(el){el.textContent=live?d[el.dataset.webLabel]:el.dataset.sampleLabel;});
    host.querySelectorAll('.sample-content').forEach(function(el){el.hidden=live;});host.querySelectorAll('.web-content').forEach(function(el){el.hidden=!live;});
    bars(document.getElementById('totalSpark'),live?web.hours:seedHours);
    bars(document.getElementById('weekSpark'),live?web.hours:seedWeek);
    bars(document.getElementById('monthSpark'),live?web.hours:seedMonth);
    bars(document.getElementById('dashboardHours'),live?web.hours:seedHours);
    document.getElementById('chartScope').textContent=live?d.session:d.today;
    var values=live?cats.map(function(k){return web.categories[k];}):[7900,920,1400,899,1000,361];
    var sum=values.reduce(function(a,b){return a+b;},0),strip=document.getElementById('categoryStrip'),legend=document.getElementById('categoryLegend');strip.replaceChildren();legend.replaceChildren();
    cats.forEach(function(category,index){var bar=document.createElement('i');bar.style.width=(sum?values[index]/sum*100:0)+'%';bar.style.background=catColors[index];strip.appendChild(bar);var item=document.createElement('span');var dot=document.createElement('i');dot.style.background=catColors[index];item.appendChild(dot);item.appendChild(document.createTextNode(d[category]+' '+format(values[index])));legend.appendChild(item);});
    document.getElementById('categoryTotal').textContent=format(sum);
    paintKeys();if(live)renderWebPages();
    renderPractice();
  }
  function followCaret(){
    if(practice.hidden)return;
    if(scrollFrame!==null)cancelAnimationFrame(scrollFrame);
    scrollFrame=requestAnimationFrame(function(){
      scrollFrame=null;
      var cursor=input.selectionDirection==='backward'?input.selectionStart:input.selectionEnd;
      var current=characterNodes[Math.min(cursor,reference.length-1)]||endCaret;
      var top=current.getBoundingClientRect().top-prompt.getBoundingClientRect().top;
      var lineHeight=parseFloat(getComputedStyle(prompt).lineHeight);
      var offset=Math.max(0,Math.min(top-lineHeight*2,prompt.offsetHeight-practiceViewport.clientHeight));
      prompt.style.transform='translateY(-'+offset+'px)';input.scrollTop=offset;
    });
  }
  function renderPractice(){
    var value=input.value,result=stats.compare(reference,value),cursor=input.selectionDirection==='backward'?input.selectionStart:input.selectionEnd;
    if(value!==lastValue||cursor!==lastCursor||finished!==lastFinished){
      referenceChars.forEach(function(char,index){var span=characterNodes[index];span.className=index<value.length?(value[index]===char?'correct':'incorrect'):'';if(index===cursor&&!finished)span.classList.add('caret');});
      endCaret.className=cursor===reference.length&&!finished?'caret':'';
      var progress=result.correct/reference.length;
      photo.style.setProperty('--reveal-radius',(2+progress*130)+'%');
      photo.style.setProperty('--veil-opacity',String(.94*(1-progress)));
      photo.classList.toggle('is-complete',finished);
      document.getElementById('photoProgress').textContent=Math.floor(progress*100)+'%';
      lastValue=value;lastCursor=cursor;lastFinished=finished;followCaret();
    }
    document.getElementById('practiceWpm').textContent=Math.round(result.correct/5/(Math.max(1000,activeMs())/60000));
    document.getElementById('practiceAccuracy').textContent=result.accuracy===null?'—':result.accuracy+'%';
    document.getElementById('practiceTime').textContent=time(activeMs());
    document.getElementById('practiceCount').textContent=format(web.total);
  }
  function reset(){
    stopClock();elapsed=0;web=stats.create();input.value='';finished=false;composing=false;
    keys.forEach(function(key){key.classList.remove('is-pressed');});status.textContent=running?'':d.paused;render();
  }
  host.querySelectorAll('button[data-source]').forEach(function(button){button.addEventListener('click',function(event){
    if(mode===button.dataset.source)return;
    stopClock();mode=button.dataset.source;keys.forEach(function(key){key.classList.remove('is-pressed');});render();followCaret();animatePage(event.detail===0);
  });});
  host.querySelectorAll('[data-range]').forEach(function(button){button.addEventListener('click',function(event){if(range===button.dataset.range)return;range=button.dataset.range;render();animatePage(event.detail===0);});});
  toggle.addEventListener('click',function(){running=!running;stopClock();status.textContent=running?(finished?d.complete:''):d.paused;render();});
  document.getElementById('restartPractice').addEventListener('click',function(){reset();if(running)input.focus({preventScroll:true});});
  input.maxLength=reference.length;
  input.addEventListener('keydown',function(event){
    if(mode!=='web'||!running||finished||event.key==='Tab'||event.key==='Escape'||event.metaKey||event.ctrlKey||event.altKey)return;
    // IME Process/Unidentified events have no trustworthy physical key code.
    if(event.code==='Unidentified'||event.keyCode===229)return;
    if(stats.record(web,event.code,Date.now(),new Date().getHours())){
      startClock();keys.forEach(function(key){if(key.codes.includes(event.code)){key.classList.add('is-pressed');}});render();
    }
  });
  input.addEventListener('keyup',function(event){keys.forEach(function(key){if(key.codes.includes(event.code))key.classList.remove('is-pressed');});renderPractice();});
  input.addEventListener('focus',function(){if(input.value)startClock();renderPractice();});
  input.addEventListener('blur',function(){stopClock();keys.forEach(function(key){key.classList.remove('is-pressed');});renderPractice();});
  input.addEventListener('click',renderPractice);
  input.addEventListener('select',renderPractice);
  new ResizeObserver(followCaret).observe(practiceViewport);
  document.fonts.ready.then(followCaret);
  input.addEventListener('compositionstart',function(){composing=true;});
  function changed(){
    if(mode!=='web'||!running||finished||composing)return;
    startClock();var result=stats.compare(reference,input.value);
    finished=result.complete;if(finished)stopClock();
    status.textContent=finished?d.complete:!web.total?d.inputMethod:'';
    render();
  }
  input.addEventListener('compositionend',function(){composing=false;changed();});
  input.addEventListener('input',changed);
  ['paste','drop'].forEach(function(name){input.addEventListener(name,function(event){event.preventDefault();status.textContent=d.noPaste;});});
  input.addEventListener('beforeinput',function(event){if(/insertFrom(Paste|Drop)/.test(event.inputType)){event.preventDefault();status.textContent=d.noPaste;}});
  document.addEventListener('visibilitychange',function(){if(document.hidden){stopClock();keys.forEach(function(key){key.classList.remove('is-pressed');});}});
  // One bounded timer, no per-key event log. Rebuild UI only while live and visible.
  window.setInterval(function(){if(mode==='web'&&!document.hidden&&!host.hasAttribute('data-animating')){if(running){document.getElementById('kpm').textContent=format(stats.kpm(web,Date.now()));}host.querySelector('[data-stat="thirty"]').textContent=time(activeMs());renderPractice();}},1000);
  show('dashboard',true);render();
  var entryObserver=new IntersectionObserver(function(entries){if(entries.some(function(entry){return entry.isIntersecting;})){animatePage(false);entryObserver.disconnect();}},{threshold:.2});
  entryObserver.observe(host.querySelector('.window'));
})();
