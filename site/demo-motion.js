// Presentation only. Values are finalized before motion, never written into the data model.
var RuaKeyDemoMotion = (function(){
  'use strict';
  var ease='cubic-bezier(.22,1,.36,1)';
  function create(root){
    var preference=window.matchMedia('(prefers-reduced-motion: reduce)');
    var animations=[],restores=[],epoch=0;
    function finish(){
      epoch++;
      animations.forEach(function(animation){animation.cancel();});animations=[];
      restores.forEach(function(restore){restore();});restores=[];
      root.removeAttribute('data-animating');
    }
    function play(element,frames,duration,delay){
      var animation=element.animate(frames,{duration:duration,delay:delay||0,easing:ease,fill:'both'});
      animations.push(animation);return animation;
    }
    function visible(element){return element.getClientRects().length>0;}
    function roll(element,index){
      var saved=Array.from(element.childNodes),content=element.textContent;
      if(!/^\s*[\d.,]+(?:\s|%|[a-zA-Z]|$)/.test(content))return;
      var accessible=document.createElement('span');accessible.className='sr-only';accessible.textContent=content;
      var visual=document.createElement('span');visual.className='rolling-value';visual.setAttribute('aria-hidden','true');
      var digitCount=(content.match(/\d/g)||[]).length,digitIndex=0;
      // Clone any unit spans so their smaller type and localization are preserved.
      function append(node,parent){
        if(node.nodeType!==3){var clone=node.cloneNode(false);parent.appendChild(clone);Array.from(node.childNodes).forEach(function(child){append(child,clone);});return;}
        Array.from(node.textContent).forEach(function(char){
          if(!/\d/.test(char)){parent.appendChild(document.createTextNode(char));return;}
          var digit=Number(char),steps=10+digit;
          var slot=document.createElement('span');slot.className='digit-slot';
          var track=document.createElement('span');track.className='digit-track';
          for(var n=0;n<=steps;n++){var cell=document.createElement('span');cell.textContent=n%10;track.appendChild(cell);}
          slot.appendChild(track);parent.appendChild(slot);
          play(track,[{transform:'translateY(0)'},{transform:'translateY(-'+(steps*1.1)+'em)'}],660+digitIndex*24,Math.min(index*25,100)+(digitCount-digitIndex-1)*18);
          digitIndex++;
        });
      }
      saved.forEach(function(node){append(node,visual);});
      var placeholder=document.createElement('span');placeholder.className='rolling-placeholder';placeholder.setAttribute('aria-hidden','true');saved.forEach(function(node){placeholder.appendChild(node);});
      element.classList.add('rolling-number');element.replaceChildren(placeholder,accessible,visual);
      restores.push(function(){if(visual.parentNode===element){element.replaceChildren.apply(element,saved);element.classList.remove('rolling-number');}});
    }
    function enter(panel,instant){
      finish();if(instant||preference.matches||document.hidden)return;
      var token=epoch;root.dataset.animating=panel.dataset.page;
      panel.querySelectorAll('.v,.session-readout,.dstat b,.pc,.fp-read .row b,#categoryTotal').forEach(function(el,i){if(visible(el))roll(el,i);});
      panel.querySelectorAll('.mini-spark,.activity-bars,.hourbars').forEach(function(chart){
        if(!visible(chart))return;
        Array.from(chart.children).forEach(function(bar,i){bar.style.transformOrigin='50% 100%';var alpha=getComputedStyle(bar).opacity;play(bar,[{transform:'scaleY(.015)',opacity:.2},{transform:'scaleY(1)',opacity:alpha}],620,Math.min(i*12,180));});
      });
      panel.querySelectorAll('.track i,.category-strip').forEach(function(el,i){if(visible(el)){el.style.transformOrigin='0 50%';play(el,[{transform:'scaleX(.015)'},{transform:'scaleX(1)'}],650,i*35);}});
      panel.querySelectorAll('.chart-area').forEach(function(el,i){el.style.transformBox='fill-box';el.style.transformOrigin='50% 100%';play(el,[{transform:'scaleY(.02)',opacity:.2},{transform:'scaleY(1)',opacity:getComputedStyle(el).opacity}],650,i*60);});
      panel.querySelectorAll('.chart-radar').forEach(function(el){el.style.transformBox='fill-box';el.style.transformOrigin='50% 50%';play(el,[{transform:'scale(.55)',opacity:0},{transform:'scale(1)',opacity:1}],700,50);});
      panel.querySelectorAll('.blob').forEach(function(el,i){play(el,[{transform:'scale(.65)',opacity:0},{transform:'scale(1)',opacity:1}],680,i*70);});
      panel.querySelectorAll('#heroBoard .macrow').forEach(function(el,i){play(el,[{opacity:.2,transform:'translateY(4px)'},{opacity:1,transform:'translateY(0)'}],420,i*35);});
      panel.querySelectorAll('.empty-feature').forEach(function(el){play(el,[{opacity:.2},{opacity:1}],220);});
      if(!animations.length){root.removeAttribute('data-animating');return;}
      Promise.all(animations.map(function(animation){return animation.finished.catch(function(){});})).then(function(){if(token===epoch)finish();});
    }
    preference.addEventListener('change',finish);
    document.addEventListener('visibilitychange',function(){if(document.hidden)finish();});
    return {enter:enter,finish:finish};
  }
  return {create:create};
})();
