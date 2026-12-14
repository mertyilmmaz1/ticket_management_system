{{flutter_js}}
{{flutter_build_config}}

// Sürüm güncellemesi / önbellek tazeleme.
//
// Eski hosting ayarı (build 18 ve öncesi) main.dart.js ile ikon yazı
// tiplerini tarayıcıya 1 yıl "immutable" olarak önbelleğe aldırıyordu:
// yeni sürüm yayınlansa da telefon eski kodu çalıştırmaya devam ediyordu.
//
//  1) main.dart.js her derlemede FARKLI bir adresten istenir
//     (main.dart.js?v=<BUILD>): eski önbellek kaydı hiç kullanılmaz; geri
//     alma (rollback) sonrası tekrar ileri yayında da doğru sürüm gelir.
//  2) Yazı tipleri sürüm değişince bir kez ağdan zorla indirilir
//     (cache: 'reload' tarayıcı önbelleğini de günceller).
//
// BUILD, lib/core/app_version.dart içindeki appBuildNumber ile AYNI olmalı
// (test/app_version_test.dart bunu denetler).
(function () {
  var BUILD = '19';
  var MARK_KEY = 'adisyon-cache-mark';
  var MARK = 'b' + BUILD;
  var FONTS = [
    'assets/fonts/MaterialIcons-Regular.otf',
    'assets/packages/cupertino_icons/assets/CupertinoIcons.ttf',
  ];

  var started = false;
  function start() {
    if (started) return;
    started = true;
    try {
      var builds = (_flutter.buildConfig && _flutter.buildConfig.builds) || [];
      builds.forEach(function (b) {
        // Yalnızca yayın derlemesi (dart2js); geliştirme (DDC) dokunulmaz.
        if (
          b.compileTarget === 'dart2js' &&
          b.mainJsPath &&
          b.mainJsPath.indexOf('?') < 0
        ) {
          b.mainJsPath = b.mainJsPath + '?v=' + BUILD;
        }
      });
    } catch (e) {}
    _flutter.loader.load();
  }

  var done = false;
  try {
    done = window.localStorage.getItem(MARK_KEY) === MARK;
  } catch (e) {}
  if (done || !window.fetch || !window.Promise) {
    start();
    return;
  }

  var refresh = Promise.all(
    FONTS.map(function (f) {
      return fetch(f, { cache: 'reload' })
        .then(function (r) {
          if (r.status === 404) return true; // pakette olmayan dosya
          if (!r.ok) return false; // 5xx/429: sonraki açılışta tekrar dene
          // Gövde tamamen okunmadan önbelleğe yazılmaz.
          return r.arrayBuffer().then(function () {
            return true;
          });
        })
        .catch(function () {
          return false;
        });
    })
  ).then(function (results) {
    if (results.every(Boolean)) {
      try {
        window.localStorage.setItem(MARK_KEY, MARK);
      } catch (e) {}
    }
  });
  // Yazı tipleri küçük dosyalar; bağlantı takılırsa uygulama yine açılır.
  var timeout = new Promise(function (resolve) {
    setTimeout(resolve, 6000);
  });
  Promise.race([refresh, timeout]).then(start, start);
})();
