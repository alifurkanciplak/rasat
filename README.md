# Rasat

Rasat, Apple Silicon Mac'ler için yerel bir sistem izleme ve analiz uygulamasıdır. Adı "gözlem" demektir (rasathane). MacBook Air M4 üzerinde geliştirildi ve denendi.

![Genel Bakış](docs/genel-bakis.png)

- **Çip topografyası:** Genel Bakış sayfasındaki 3B şekilde yükseklik kullanımı, renk sıcaklığı gösterir. Sürükleyerek döndürülür; etiketler ilgili sayfayı açar.
- **Kayıt şeridi:** Tüm ölçümler tek zaman imlecini paylaşır. İmleç bir ana gelince o dakikanın en yoğun süreçleri de görünür.
- **Gözlem ve yorum ayrı:** Her gözlem ölçülen değeri söyler; olası nedenler ayrı ve "olası" olarak yazılır. `hesap` ve `tahmin` etiketleri doğrudan ölçülmeyen değerleri belirtir.
- **Salt okunur:** Rasat süreç sonlandırmaz, dosya silmez, yönetici parolası istemez ve hiçbir veriyi ağa göndermez.

## Kurulum

Gerekenler: macOS 15 veya üstü, Apple Silicon, Swift 6.2 içeren Command Line Tools (`xcode-select --install`). Xcode gerekmez, dış bağımlılık yoktur.

```sh
Scripts/build-app.sh          # dist/Rasat.app oluşturur
cp -R dist/Rasat.app /Applications/
open /Applications/Rasat.app
```

Hazır uygulama [Releases](https://github.com/alifurkanciplak/rasat/releases) sayfasındadır. Geçici (ad-hoc) imzalıdır ve Apple tarafından noter onaylı değildir, bu yüzden indirildiğinde macOS ilk açılışı engeller. Güveniyorsan Sistem Ayarları > Gizlilik ve Güvenlik bölümünden "Yine de Aç"ı seç. Kendi derlediğin kopyada bu uyarı çıkmaz.

| Komut | İşlev |
|---|---|
| `Scripts/test.sh` | Testleri çalıştırır |
| `open -a Rasat --args --menubar` | Penceresiz, yalnızca menü çubuğunda başlatır |
| `open -a Rasat --args -page heat` | Belirli bir sayfayla açar |
| `Rasat.app/Contents/MacOS/Rasat --probe` | Arayüz açmadan ölçümleri JSON olarak yazar |

Kaldırmak için uygulamayı ve `~/Library/Application Support/Rasat` klasörünü sil.

## Sayfalar

Genel Bakış, İşlemci ve GPU, Isı, Bellek, Depolama, Ağ, Enerji, Süreçler, Zaman Çizelgesi, Gözlemler, Donanım. İlk dokuzu ⌘1–⌘9 ile açılır. Menü çubuğunda gösterilecek değerler, bildirim kuralları, eşikler ve saklama süresi Ayarlar'dadır (⌘,). Zaman Çizelgesi JSON ve CSV dışa aktarır.

![Isı](docs/isi.png)

## Mimari

```
CProbe (C)        SMC, IOReport, HID, Mach, libproc, NVMe SMART, dizin okuma
RasatCore (Swift) Ölçüm sınıfları, Sampler, HistoryStore (SQLite), Insight kuralları, DiskScanner
Rasat (SwiftUI)   Observatory (durum), sayfalar, çizimler, menü çubuğu, ayarlar
```

- `Sampler` bir actor'dür ve yalnızca görünen sayfanın istediğini ölçer. Pencere açıkken varsayılan aralık 2 saniyedir. Pencere görünmüyorken 5 saniyeye çıkar ve çizim durur.
- Farklı ölçümlerin farklı aralıkları vardır: pil 5–20 sn, birimler 30–120 sn, SMART 30 dk.
- Geçmiş üç kademede tutulur: 10 saniyelik kayıtlar 1 gün, 1 dakikalık kayıtlar 7 gün, 15 dakikalık kayıtlar seçilen süre boyunca (varsayılan 90 gün).
- Gözlem kuralları saf fonksiyonlardır, bu yüzden donanım olmadan test edilir.

## Metrikler ve kaynakları

| Metrik | Kaynak | Not |
|---|---|---|
| CPU kullanımı, çekirdek başına | Mach `host_processor_info` | Açık API |
| Çekirdek ve GPU hızı | IOReport bekleme süreleri + DVFS tablosu | Hesap; uyanık geçen sürenin ortalaması |
| GPU kullanımı, süreç başına GPU | IOAccelerator | GPU çekirdeği başına veri yok |
| Bellek, baskı, takas | `host_statistics64`, `sysctl` | "Kullanılan" = uygulama + sabit + sıkıştırılmış |
| CPU, GPU, SoC sıcaklığı | SMC ham anahtarları | M4 eşlemesi yük testiyle bulundu |
| SSD, pil, PMU sıcaklığı | HID sensörleri | |
| Termal baskı | `com.apple.system.thermalpressurelevel` | |
| Sistem gücü | SMC `PSTR` | |
| CPU gücü | SMC `PP0b` + `PPbb` | Yalnızca Mac16,12; ağır yükte alt sınır |
| GPU gücü | IOReport enerji sayacı | |
| Disk hızı, SMART | IOBlockStorageDriver, NVMe SMART | SMART yalnızca dahili sürücüde |
| Birimler, APFS | Foundation, DiskArbitration, `diskutil` | |
| Yer analizi | `getattrlistbulk` | Ayrılan boyut; sabit bağlar bir kez sayılır, klonlar ve seyrek dosyalar ayrıca gösterilir |
| Ağ hızı | Arayüz sayaçları | Yalnızca fiziksel arayüzler |
| Süreç başına ağ | `nettop` | Yalnızca Ağ sayfası açıkken |
| Pil | AppleSmartBattery | Kalan süre macOS tahminidir |
| Süreçler | libproc, başka kullanıcılar için `ps` | |

### Desteklenmeyenler

- **Fan hızı:** MacBook Air'de fan yoktur. Fanlı Mac'lerde kod yolu vardır ama denenmedi.
- **ANE ve bellek gücü, GPU çekirdeği başına kullanım:** Güvenilir bir kaynak bulunamadı, bu yüzden gösterilmez.
- **Başka kullanıcıların süreçlerinde güç, disk ve iş parçacığı:** Yönetici izni gerektirir. Bu süreçlerde bellek değeri yerleşik boyuttur (RSS) ve Etkinlik Monitörü'nden düşük olabilir.
- **Harici SSD SMART:** Okunmaz.

## Doğrulama

Tüm ölçümler MacBook Air M4 (Mac16,12, 16 GB), macOS 27.0.1 üzerinde yapıldı.

`Scripts/test.sh`: 5 grupta 34 test geçti. Testler gerçek donanım okumalarını, geçmiş kademelerini, bozuk veritabanını, gözlem kurallarını ve tarayıcıyı (sabit bağ, klon, seyrek dosya, sembolik bağ) kapsar.

| Karşılaştırma | Rasat | Referans |
|---|---|---|
| Toplam CPU, 3 iş parçacığı yükü | %37,7 | `top` %40,0 (pencereler tam çakışmaz) |
| Tek sürecin CPU'su | %299,6 | `ps` süre farkı %299,5 |
| Sabit, sıkıştırılmış, etkin, boş bellek | | `vm_stat` ile en çok 0,02 GB fark |
| Disk, sabit okuma yükü | 15,0 MB/sn | `iostat` 14,2 MiB/sn (14,9 MB/sn) |
| Ağ | 67 KB/sn alınan | `netstat` 2 sn'lik örneklerde 56–78 KB/sn |
| `/Applications` boyutu | 88,8 GB, 432.801 dosya | `du` 88,76 GB |
| E kümesi gücü | 0,37 W | Çekirdek enerji sayacı 0,39 W |

`/Applications` taraması 1,4–3,1 saniye sürdü.

Rasat'ın kendi kullanımı (release, 2 saniye aralık). CPU değeri tek çekirdeğe orandır; 10 çekirdekli toplam için ona böl.

| Durum | CPU | Bellek |
|---|---|---|
| Yalnızca menü çubuğu, 5 dakika | %0,3 | 22–24 MB |
| Pencere bir kez açıldıktan sonra kapalı | %0,3–0,4 | yaklaşık 54 MB |
| Genel Bakış | %1,6–4,0 | 61–111 MB |
| İşlemci, Süreçler, Depolama | %0,9–2,6 | 73–99 MB |
| Ağ, 5 dakika | %2,0, ayrıca `nettop` %0,5 | 55–105 MB |

Veritabanı 90 günlük saklamada yaklaşık 30 MB'ta dengelenir. Bu, satır boyutundan hesaplanmış bir tahmindir.

**Doğrulanmayanlar:** bildirimin ekranda görünmesi (izin penceresi gerektirir), kaydetme penceresinden dışa aktarma (dosya biçimi testlidir), VoiceOver ile baştan sona kullanım, harici disk, adaptörle şarj, M4 Air dışındaki Mac'ler ve 5 dakikadan uzun kesintisiz çalışma. Thread Sanitizer bu macOS sürümündeki Command Line Tools ile çalışmıyor; eşzamanlılık denetimi Swift 6 dil kipinin derleme kontrollerine dayanır.

## Bilinen sınırlar

- SMC ve IOReport belgelenmemiş arayüzlerdir. Bir macOS güncellemesi bunları değiştirebilir; değer okunamazsa Rasat bunu yazar, tahmin göstermez.
- P kümesi güç sensörü yaklaşık 6,5 W'ta doyar. Çekirdeğin enerji sayacı aynı anda 9,1 W gösterdi. Bu durumda değer "en az" diye yazılır.
- M4 dışındaki çiplerde sıcaklık sensörleri yaygın adlandırmaya göre gruplanır ve öyle etiketlenir. Bu yol yalnızca kod olarak vardır, başka donanımda denenmedi.
- APFS klonlarının paylaştığı bloklar kesin olarak bölüştürülemez. Bir klasörün toplamı, silindiğinde boşalacak yerden büyük olabilir.
- Belgeler, Masaüstü gibi klasörleri tararken macOS izin sorar. İzin verilmeyen yerler "Tarama notları"nda listelenir.
- "Sürekli büyüyen süreç belleği" en az 20 dakika, "Alışılmadık kullanım" en az bir günlük kayıt ister.

## Lisans

[MIT](LICENSE)
