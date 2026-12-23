// ── language switcher: close when clicking elsewhere ─────
(function(){
  var d=document.querySelector('.langsel'); if(!d) return;
  document.addEventListener('keydown',function(e){if(e.key==='Escape' && d.open){d.open=false;d.querySelector('summary').focus();}});
  document.addEventListener('click', function(e){ if(d.open && !d.contains(e.target)) d.open=false; });
})();

// Header stays legible over the product preview; layout height is reserved in CSS.
(function(){
  var header=document.querySelector('.nav');if(!header)return;
  function update(){header.classList.toggle('is-scrolled',window.scrollY>12);}
  window.addEventListener('scroll',update,{passive:true});update();
})();
