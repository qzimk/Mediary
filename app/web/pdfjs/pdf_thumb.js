/* Mediary · PDF first-page rasterizer (PRD 2.0 content thumbnails) */
(function () {
  if (typeof pdfjsLib === 'undefined') {
    window.mediaryPdfThumb = null;
    return;
  }
  pdfjsLib.GlobalWorkerOptions.workerSrc = 'pdfjs/pdf.worker.min.js';
  window.mediaryPdfThumb = async function (data) {
    try {
      var doc = await pdfjsLib.getDocument({ data: data }).promise;
      var page = await doc.getPage(1);
      var base = page.getViewport({ scale: 1 });
      var scale = Math.min(1.4, Math.max(0.6, 760 / base.width));
      var viewport = page.getViewport({ scale: scale });
      var canvas = document.createElement('canvas');
      canvas.width = Math.round(viewport.width);
      canvas.height = Math.round(viewport.height);
      var ctx = canvas.getContext('2d');
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      await page.render({ canvasContext: ctx, viewport: viewport }).promise;
      var url = canvas.toDataURL('image/jpeg', 0.82);
      return { url: url, width: canvas.width, height: canvas.height };
    } catch (e) {
      console.warn('[mediary] pdf thumb failed', e);
      return null;
    }
  };
})();
