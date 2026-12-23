// Aggregate-only session model. No text, key sequence, storage or network.
// Time buckets contain totals only; per-key counts have no timestamps.
(function(root){
  'use strict';
  function create(){return {total:0,deletes:0,peak:0,keys:Object.create(null),categories:{letters:0,digits:0,spaces:0,deletes:0,modifiers:0,other:0},hours:Array(24).fill(0),seconds:new Map()};}
  function classify(code){
    if(/^Key[A-Z]$/.test(code))return 'letters';
    if(/^(Digit[0-9]|Numpad[0-9])$/.test(code))return 'digits';
    if(code==='Space')return 'spaces';
    if(code==='Backspace'||code==='Delete')return 'deletes';
    if(/^(Shift|Control|Alt|Meta)(Left|Right)$/.test(code))return 'modifiers';
    return 'other';
  }
  function kpm(state,now){
    var second=Math.floor(now/1000), count=0;
    state.seconds.forEach(function(v,k){if(k<=second-60||k>second)state.seconds.delete(k);else count+=v;});
    return count;
  }
  function record(state,code,now,hour){
    // Restrict stored keys to the browser's finite physical-key code vocabulary.
    if(!/^(Key[A-Z]|Digit[0-9]|Numpad(?:[0-9]|Add|Subtract|Multiply|Divide|Decimal|Enter)|F(?:[1-9]|1[0-2])|Arrow(?:Left|Right|Up|Down)|(?:Shift|Control|Alt|Meta)(?:Left|Right)|Space|Backspace|Delete|Enter|Tab|Escape|CapsLock|Backquote|Minus|Equal|BracketLeft|BracketRight|Backslash|Semicolon|Quote|Comma|Period|Slash)$/.test(code))return false;
    var category=classify(code), second=Math.floor(now/1000);
    state.total++;state.categories[category]++;if(category==='deletes')state.deletes++;
    state.keys[code]=(state.keys[code]||0)+1;state.hours[hour]++;
    state.seconds.set(second,(state.seconds.get(second)||0)+1);
    state.peak=Math.max(state.peak,kpm(state,now));return true;
  }
  function compare(reference,value){
    var expected=Array.from(reference),typed=Array.from(value),correct=0;
    typed.forEach(function(c,i){if(c===expected[i])correct++;});
    return {correct:correct,length:typed.length,accuracy:typed.length?Math.round(correct/typed.length*100):null,complete:value===reference};
  }
  var api={create:create,classify:classify,kpm:kpm,record:record,compare:compare};
  if(typeof module!=='undefined'&&module.exports)module.exports=api;else root.RuaKeyDemoStats=api;
})(typeof window==='undefined'?{}:window);
