// Yerel Firebase EMÜLATÖRÜNE sahte test verisi yazar. Canlı veriye ASLA
// dokunmaz: yalnızca localhost adreslerine istek atar, aksi halde çıkar.
//
// Kullanım:
//   firebase emulators:start --only firestore,auth --project ticket-management1
//   node scripts/emulator-seed.mjs
//   flutter run -d chrome --web-port 5300 \
//     --dart-define=USE_EMULATOR=true --dart-define=TABLET_ON_WEB=true
//
// Test girişi (yalnızca emülatör):
//   e-posta: kasa@adisyon.test   şifre: Test-Adisyon-2026
//
// Veride, canlıda görülen hatalı kayıt kalıpları da bilerek vardır
// (manuel tutar + kapat → fazla tahsilat, fiyat ezilmesi → eksik kayıt,
// aynı masada iki açık adisyon, silinmiş masada açık adisyon, eski paket).

const PROJECT = 'ticket-management1';
const FS = 'http://localhost:8080';
const AUTH = 'http://localhost:9099';
for (const url of [FS, AUTH]) {
  if (!new URL(url).hostname.match(/^(localhost|127\.0\.0\.1)$/)) {
    console.error('Güvenlik: yalnızca localhost emülatörüne yazılır.');
    process.exit(1);
  }
}

const EMAIL = 'kasa@adisyon.test';
const PASSWORD = 'Test-Adisyon-2026';
const TENANT = 'demo-sube-1';

// ── Firestore REST değer dönüştürücü ─────────────────────────────────────
function val(v) {
  if (v === null || v === undefined) return { nullValue: null };
  if (typeof v === 'boolean') return { booleanValue: v };
  if (typeof v === 'number') {
    return Number.isInteger(v) ? { integerValue: String(v) } : { doubleValue: v };
  }
  if (typeof v === 'string') return { stringValue: v };
  if (Array.isArray(v)) return { arrayValue: { values: v.map(val) } };
  return { mapValue: { fields: fields(v) } };
}
function fields(obj) {
  const out = {};
  for (const [k, v] of Object.entries(obj)) if (v !== undefined) out[k] = val(v);
  return out;
}
const base = `${FS}/v1/projects/${PROJECT}/databases/(default)/documents`;
async function put(path, data) {
  const res = await fetch(`${base}/${path}`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer owner' },
    body: JSON.stringify({ fields: fields(data) }),
  });
  if (!res.ok) throw new Error(`${path}: ${res.status} ${await res.text()}`);
}

// ── Deterministik rastgele ───────────────────────────────────────────────
let seed = 42;
const rnd = () => ((seed = (seed * 1103515245 + 12345) % 2 ** 31) / 2 ** 31);
const pick = (a) => a[Math.floor(rnd() * a.length)];

async function main() {
  // Emülatördeki eski veriyi temizle.
  await fetch(`${FS}/emulator/v1/projects/${PROJECT}/databases/(default)/documents`, {
    method: 'DELETE',
  });
  await fetch(`${AUTH}/emulator/v1/projects/${PROJECT}/accounts`, { method: 'DELETE' });

  const signUp = await fetch(
    `${AUTH}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=emulator`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: EMAIL, password: PASSWORD, returnSecureToken: true }),
    },
  ).then((r) => r.json());
  const uid = signUp.localId;
  if (!uid) throw new Error('Auth emülatörü kullanıcı oluşturamadı: ' + JSON.stringify(signUp));

  await put(`tenants/${TENANT}`, {
    name: 'Demo Tantuni · Şube 1',
    ownerUid: uid,
    memberUids: [uid],
    createdAt: Date.now(),
  });
  await put(`tenants/demo-sube-2`, {
    name: 'Demo Tantuni · Şube 2',
    ownerUid: uid,
    memberUids: [uid],
    createdAt: Date.now(),
  });

  const cats = [
    { id: 'c-et', name: 'Et', sortOrder: 0 },
    { id: 'c-tavuk', name: 'Tavuk', sortOrder: 1 },
    { id: 'c-icecek', name: 'İçecekler', sortOrder: 2 },
  ];
  for (const c of cats) await put(`tenants/${TENANT}/categories/${c.id}`, { name: c.name, sortOrder: c.sortOrder });

  const products = [
    ['p1', 'Et Yoğurtlu', 'c-et', 580], ['p2', 'Ekmek Arası Et', 'c-et', 320],
    ['p3', 'Lavaş Et', 'c-et', 320], ['p4', 'Tüm Et', 'c-et', 640],
    ['p5', 'Tavuk Yoğurtlu', 'c-tavuk', 370], ['p6', 'Somun Tavuk', 'c-tavuk', 200],
    ['p7', 'Lavaş Tavuk', 'c-tavuk', 170], ['p8', 'Yarım Çeyrek Tavuk', 'c-tavuk', 250],
    ['p9', 'Kola', 'c-icecek', 80], ['p10', 'Büyük Ayran', 'c-icecek', 50],
    ['p11', 'Şalgam', 'c-icecek', 60], ['p12', 'Su', 'c-icecek', 20],
    // Kategorisi silinmiş ürün (adisyonda "Diğer" grubunda görünmeli).
    ['p13', 'Künefe', 'c-silinmis', 150],
  ];
  for (const [id, name, categoryId, price] of products) {
    await put(`tenants/${TENANT}/products/${id}`, { name, categoryId, price, unit: 'adet', isDeleted: false });
  }

  for (let i = 1; i <= 12; i++) {
    await put(`tenants/${TENANT}/tables/t${i}`, { name: `Masa ${i}`, sortOrder: i - 1 });
  }

  const line = (id, p, qty, paid = qty) => ({
    id, productId: p[0], productName: p[1], unitPrice: p[3], quantity: qty, paidQuantity: paid,
  });
  const total = (items) => items.reduce((s, m) => s + m.unitPrice * m.quantity, 0);

  // ── 21 günlük kapalı adisyonlar ─────────────────────────────────────────
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  let n = 0;
  for (let d = 20; d >= 0; d--) {
    const day = new Date(today.getFullYear(), today.getMonth(), today.getDate() - d);
    const weekend = day.getDay() === 0 || day.getDay() === 6;
    const count = Math.round((weekend ? 30 : 20) + rnd() * 10);
    for (let k = 0; k < count; k++) {
      const hour = pick([11, 12, 12, 13, 13, 14, 17, 18, 19, 19, 20, 20, 20, 21, 21, 22]);
      const closedAt = new Date(day.getFullYear(), day.getMonth(), day.getDate(), hour, Math.floor(rnd() * 60)).getTime();
      if (closedAt > Date.now()) continue;
      const createdAt = closedAt - (15 + Math.floor(rnd() * 50)) * 60000;
      const isPackage = rnd() < 0.4;
      const items = [];
      const lines = 1 + Math.floor(rnd() * 3);
      for (let l = 0; l < lines; l++) {
        const p = pick(products.slice(0, 12));
        if (items.some((m) => m.productId === p[0])) continue;
        items.push(line(`i${n}_${l}`, p, 1 + Math.floor(rnd() * 3)));
      }
      const t = total(items);
      const at = closedAt;
      let payments;
      let paymentType;
      const r = rnd();
      if (r < 0.45) {
        payments = [{ id: `pay${n}a`, type: 'card', amount: t, paidAt: at, lines: [] }];
        paymentType = 'card';
      } else if (r < 0.8) {
        payments = [{ id: `pay${n}a`, type: 'cash', amount: t, paidAt: at, lines: [] }];
        paymentType = 'cash';
      } else {
        // Doğru parçalı ödeme: kısmen nakit, kalanı kart.
        const part = Math.min(t, 100 * (1 + Math.floor(rnd() * 3)));
        payments = [
          { id: `pay${n}a`, type: 'cash', amount: part, paidAt: at - 120000, lines: [] },
          ...(t - part > 0 ? [{ id: `pay${n}b`, type: 'card', amount: t - part, paidAt: at, lines: [] }] : []),
        ];
        paymentType = t - part > 0 ? 'card' : 'cash';
      }
      await put(`tenants/${TENANT}/orders/c${n}`, {
        tableId: isPackage ? '__package_1__' : `t${1 + Math.floor(rnd() * 12)}`,
        isPackage, status: 'closed', items, payments, paymentType,
        createdAt, closedAt, updatedAt: closedAt,
      });
      n++;
    }
  }

  // ── Canlıdaki HATALI kayıt kalıpları (dün ve bugün) ────────────────────
  const y = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1, 20, 15).getTime();
  // 1) Manuel 200 nakit + "kapat" kart 500 (satış 500) → fazla kayıt.
  {
    const items = [line('b1a', products[5], 1), line('b1b', products[1], 1)];
    await put(`tenants/${TENANT}/orders/bug-overpaid-1`, {
      tableId: 't4', isPackage: false, status: 'closed', items,
      payments: [
        { id: 'b1p1', type: 'cash', amount: 200, paidAt: y - 300000, lines: [] },
        { id: 'b1p2', type: 'card', amount: total(items), paidAt: y, lines: items.map((m) => ({ itemId: m.id, quantity: m.quantity, unitPrice: m.unitPrice })) },
      ],
      paymentType: 'card', createdAt: y - 3600000, closedAt: y, updatedAt: y,
    });
  }
  // 2) Aynı hata, paket.
  {
    const t2 = y + 3600000;
    const items = [line('b2a', products[0], 2)];
    await put(`tenants/${TENANT}/orders/bug-overpaid-2`, {
      tableId: '__package_2__', isPackage: true, status: 'closed', items,
      payments: [
        { id: 'b2p1', type: 'card', amount: 500, paidAt: t2 - 200000, lines: [] },
        { id: 'b2p2', type: 'cash', amount: total(items), paidAt: t2, lines: [{ itemId: 'b2a', quantity: 2, unitPrice: 580 }] },
      ],
      paymentType: 'cash', createdAt: t2 - 1800000, closedAt: t2, updatedAt: t2,
    });
  }
  // 3) Fiyat ezilmesi: 1 adet 170'ten ödendi, fiyat 200 olunca satır 200'e ezildi.
  {
    const t3 = y - 7200000;
    await put(`tenants/${TENANT}/orders/bug-underpaid-1`, {
      tableId: 't7', isPackage: false, status: 'closed',
      items: [line('b3a', products[5], 2)],
      payments: [
        { id: 'b3p1', type: 'cash', amount: 170, paidAt: t3 - 600000, lines: [{ itemId: 'b3a', quantity: 1, unitPrice: 170 }] },
        { id: 'b3p2', type: 'cash', amount: 200, paidAt: t3, lines: [{ itemId: 'b3a', quantity: 1, unitPrice: 200 }] },
      ],
      paymentType: 'cash', createdAt: t3 - 3600000, closedAt: t3, updatedAt: t3,
    });
  }
  // 4) Eski şema: payments yok.
  await put(`tenants/${TENANT}/orders/legacy-1`, {
    tableId: 't9', isPackage: false, status: 'closed',
    items: [line('l1a', products[9], 3)],
    paymentType: 'card', createdAt: y - 4000000, closedAt: y - 3000000,
  });

  // ── Açık adisyonlar ──────────────────────────────────────────────────────
  const o = Date.now();
  await put(`tenants/${TENANT}/orders/open-m2`, {
    tableId: 't2', isPackage: false, status: 'open',
    items: [line('o2a', products[1], 2, 0), line('o2b', products[8], 2, 0)],
    payments: [], createdAt: o - 25 * 60000, updatedAt: o - 20 * 60000,
  });
  // Manuel 200 nakit alınmış, kalan 340 (eski hatayı tetikleyen tam durum).
  await put(`tenants/${TENANT}/orders/open-m3`, {
    tableId: 't3', isPackage: false, status: 'open',
    items: [line('o3a', products[5], 1, 0), line('o3b', products[2], 1, 0), line('o3c', products[10], 1, 0)],
    payments: [{ id: 'o3p1', type: 'cash', amount: 200, paidAt: o - 5 * 60000, lines: [] }],
    createdAt: o - 40 * 60000, updatedAt: o - 5 * 60000,
  });
  // Aynı masada iki açık adisyon (çift açılış yarışı).
  await put(`tenants/${TENANT}/orders/open-m5-a`, {
    tableId: 't5', isPackage: false, status: 'open',
    items: [line('o5a', products[6], 1, 0)], payments: [],
    createdAt: o - 10 * 60000, updatedAt: o - 10 * 60000,
  });
  await put(`tenants/${TENANT}/orders/open-m5-b`, {
    tableId: 't5', isPackage: false, status: 'open',
    items: [line('o5b', products[9], 2, 0)], payments: [],
    createdAt: o - 9 * 60000, updatedAt: o - 9 * 60000,
  });
  // Silinmiş masaya bağlı açık adisyon.
  await put(`tenants/${TENANT}/orders/open-orphan`, {
    tableId: 't-silinmis', isPackage: false, status: 'open',
    items: [line('oxa', products[3], 1, 0)], payments: [],
    createdAt: o - 90 * 60000, updatedAt: o - 90 * 60000,
  });
  // Eski tek-paket akışından kalan (tableId yok).
  await put(`tenants/${TENANT}/orders/open-legacy-pkg`, {
    tableId: null, isPackage: true, status: 'open',
    items: [line('opa', products[4], 1, 0)], payments: [],
    createdAt: o - 60 * 60000, updatedAt: o - 60 * 60000,
  });
  // Paket 1: notlu açık sipariş.
  await put(`tenants/${TENANT}/orders/open-p1`, {
    tableId: '__package_1__', isPackage: true, status: 'open',
    items: [line('p1a', products[6], 3, 0), line('p1b', products[9], 3, 0)], payments: [],
    customerNote: 'Test Müşteri · 0500 000 00 00 · Örnek Mah.',
    createdAt: o - 15 * 60000, updatedAt: o - 15 * 60000,
  });

  console.log(`Tamam: ${n} kapalı + 4 hatalı/eski + 6 açık adisyon. uid=${uid}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
