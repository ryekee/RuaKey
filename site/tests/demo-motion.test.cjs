const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const path=require('node:path');
const source=fs.readFileSync(path.join(__dirname,'../demo-motion.js'),'utf8');

function harness({reduced=false,hidden=false}={}){
 const events={},active=[];
 const preference={matches:reduced,addEventListener(name,callback){events.preference=callback;}};
 const document={hidden,addEventListener(name,callback){events[name]=callback;}};
 const root={dataset:{},removeAttribute(name){if(name==='data-animating')delete this.dataset.animating;}};
 const bar={style:{},animate(){
  let resolve,reject;
  const animation={finished:new Promise((yes,no)=>{resolve=yes;reject=no;}),cancelled:false,
   cancel(){this.cancelled=true;reject(new Error('cancelled'));},complete(){resolve();}};
  active.push(animation);return animation;
 }};
 const chart={children:[bar],getClientRects(){return [{}];}};
 const panel=name=>({dataset:{page:name},querySelectorAll(selector){return selector==='.mini-spark,.activity-bars,.hourbars'?[chart]:[];}});
 const context={window:{matchMedia:()=>preference},document,getComputedStyle:()=>({opacity:'0.8'})};
 vm.runInNewContext(source,context);
 return {motion:context.RuaKeyDemoMotion.create(root),root,panel,events,active,document,preference};
}
const settle=()=>new Promise(resolve=>setImmediate(resolve));

test('reduced motion, keyboard navigation and hidden documents skip entrances',()=>{
 for(const option of [{reduced:true},{hidden:true},{instant:true}]){
  const h=harness(option);h.motion.enter(h.panel('dashboard'),option.instant);
  assert.equal(h.active.length,0);assert.equal(h.root.dataset.animating,undefined);
 }
});

test('an interrupted page cannot clear the new page animation',async()=>{
 const h=harness();h.motion.enter(h.panel('dashboard'));
 const previous=h.active[0];h.motion.enter(h.panel('records'));
 assert.equal(previous.cancelled,true);
 await settle();
 assert.equal(h.root.dataset.animating,'records');assert.equal(h.active[1].cancelled,false);
 h.active[1].complete();await settle();
 assert.equal(h.root.dataset.animating,undefined);
});

test('live updates, preference changes and backgrounding finish active motion',async()=>{
 const h=harness();
 for(const stop of [()=>h.motion.finish(),()=>h.events.preference(),()=>{h.document.hidden=true;h.events.visibilitychange();}]){
  h.motion.enter(h.panel('dashboard'));const animation=h.active.at(-1);
  stop();await settle();
  assert.equal(animation.cancelled,true);assert.equal(h.root.dataset.animating,undefined);
 }
});
