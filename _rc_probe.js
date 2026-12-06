(function () {
  var X = %X%, Y = %Y%;
  var el = document.elementFromPoint(X, Y);
  if (!el) { return 'no-element'; }

  // 1) 内核菜单有没有被 index.html 掐掉
  var ctx = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: X, clientY: Y });
  el.dispatchEvent(ctx);

  // 2) 应用有没有收到这次右键（Flutter 侧用 Listener 记 buttons 里的次要键）
  var common = { bubbles: true, cancelable: true, pointerType: 'mouse', clientX: X, clientY: Y, isPrimary: true };
  el.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ button: 2, buttons: 2 }, common)));
  el.dispatchEvent(new PointerEvent('pointerup', Object.assign({ button: 2, buttons: 0 }, common)));

  return 'tag=' + el.tagName + ' ctxPrevented=' + ctx.defaultPrevented;
})()