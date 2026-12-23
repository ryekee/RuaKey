const {test}=require('node:test');
const assert=require('node:assert/strict');
const stats=require('../demo-stats.js');
test('counts physical categories and deletes without retaining text or order',()=>{
 const s=stats.create();['KeyA','Space','Digit3','Backspace','KeyA'].forEach((code,i)=>stats.record(s,code,1000+i,8));
 assert.equal(s.total,5);assert.equal(s.keys.KeyA,2);assert.equal(s.deletes,1);
 assert.equal(s.categories.letters,2);assert.equal(s.hours[8],5);
 assert.deepEqual([...s.seconds.entries()],[[1,5]]);
 assert.equal(JSON.stringify(s).includes('sequence'),false);
 assert.equal(stats.record(s,'my private text',2000,8),false);assert.equal(s.total,5);
});
test('rolling minute expires, retains peak, and bounds memory over long sessions',()=>{
 const s=stats.create();for(let i=0;i<1000;i++)stats.record(s,'KeyA',i*1000,1);
 assert.equal(stats.kpm(s,999000),60);assert.equal(s.peak,60);assert.equal(s.seconds.size,60);
 assert.equal(stats.kpm(s,1059000),0);assert.equal(s.peak,60);assert.equal(s.seconds.size,0);
});
test('new sessions are empty and independent',()=>{
 const a=stats.create(),b=stats.create();stats.record(a,'KeyX',10,1);
 assert.equal(b.total,0);assert.equal(b.keys.KeyX,undefined);assert.equal(b.hours[1],0);
});
test('typing feedback supports errors, corrections, composition and exact completion',()=>{
 assert.deepEqual(stats.compare('Look','Loox'),{correct:3,length:4,accuracy:75,complete:false});
 assert.equal(stats.compare('Look','Look').complete,true);
 assert.equal(stats.compare('Look','').accuracy,null);
 assert.equal(stats.compare('Look','Look!').complete,false);
 assert.equal(stats.compare('你好','你').accuracy,100);
 assert.equal(stats.compare('Look','你好').accuracy,0);
});
