#!/bin/bash
#
# build.sh — UDE (Uyap Doküman Editörü) için native macOS .app üretir.
# Mimari otomatik algılanır: Apple Silicon (arm64) ve Intel (x86_64). Aşağıdaki
# açıklamalar arm64'ün özgün gerekçesini anlatır; Intel'de mimari-bağımsız tüm
# düzeltmeler (Java 11/keskin metin, ikonlar, kısayollar, native pencereler, e-imza,
# PDF Türkçe) aynen geçerlidir.
#
# Yaklaşım: jpackage ile arm64 **Java 11** runtime'ı GÖMÜLEREK paketlenir.
#   - Java 11 = otomatik HiDPI (JEP 263) → Retina'da KESKİN metin.
#   - Java 8'de arm64 Swing Retina render etmiyordu (bulanık); Java 11 çözer.
#   - UDE Java 8 bytecode'u Java 11'de çalışır (WebLaF illegal-access uyarıyla geçer).
#   - UDE'nin kullandığı eski `com.apple.eawt` API'si Java 11'de kaldırıldı → küçük bir
#     "eawt-shim" (scripts/eawt-shim) ile sağlanır; dosya-açma Java 11'in native
#     dispatcher'ına reflection ile köprülenir → çift-tık ile .udf açma korunur.
#
# Engeller ve çözümleri (detay: claudedocs/ARM-derleme-plani.md):
#   1) x64 launcher        -> jpackage native arm64 launcher (in-process JVM)
#   2) Java 8 Retina yok    -> Java 11 runtime gömülür
#   3) com.apple.eawt yok   -> eawt-shim (--patch-module java.desktop)
#   4) sqlite-jdbc 3.7.2    -> 3.46.x (arm64 dylib)
#   5) e-imza kart görünmüyor -> javax.smartcardio macOS'ta PCSC native'i varsayılan
#      yolda bulamıyor; jpackage'a -Dsun.security.smartcardio.library=<PCSC.framework>
#      java-option'ı gömülür (cfg'ye yansır, ad-hoc imzayla tutarlı).
#   + ASCII executable adı (codesign Türkçe karakterle bozuluyor) + ad-hoc imza
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD="$ROOT/build"
VENDOR="$ROOT/vendor"
DOWNLOADS="$ROOT/downloads"
SRC_APP_DIR="$BUILD/_src"
SHIM_SRC="$SCRIPT_DIR/eawt-shim"
ICONS_SRC="$SCRIPT_DIR/icons"
TEXTKEYS_SRC="$SCRIPT_DIR/macos-textkeys"
ZOOM_SRC="$SCRIPT_DIR/macos-zoom"
FOP_SRC="$SCRIPT_DIR/macos-fop"
FD_SRC="$SCRIPT_DIR/macos-filedialog"   # native macOS dosya pencereleri yaması
IMG_SRC="$SCRIPT_DIR/macos-imagefull"   # satır-içi imaj tam-çözünürlük (bulanıklık) yaması
SKIN_SRC="$SCRIPT_DIR/skin"             # modern düz skin + Flamingo şerit paint yaması
PASTE_SRC="$SCRIPT_DIR/macos-pasteimage" # panodan imaj yapıştırma (macOS cast) yaması
PASTERICH_SRC="$SCRIPT_DIR/macos-pasterich" # harici stilli yapıştırma (Word/tarayıcı/PDF→UDE) yaması
RESIZE_SRC="$SCRIPT_DIR/macos-imgresize" # fare ile imaj boyutlandırma yaması
LIVETOGGLE_SRC="$SCRIPT_DIR/macos-livetoggle" # otomatik düzeltme seçenekleri anında etkin
ANTET_SRC="$SCRIPT_DIR/antet" # Antetlerim: arka plan diyaloğunda kişisel antet bölümü
CARET_SRC="$SCRIPT_DIR/macos-caret"     # metin imleci temiz 1px çizim yaması
PDFFRESH_SRC="$SCRIPT_DIR/macos-pdffresh" # PDF dışa aktarımı canlı belgeden taze serialize (bayat önbellek düzeltmesi)
LINESPACING_SRC="$SCRIPT_DIR/macos-linespacing" # native satır aralığı menüsüne 1.5 ekleyen yama
IMGFIX_SRC="$SCRIPT_DIR/macos-imagefix" # okunamayan görselde uyarı + eklenen görseli sayfaya sığdırma
BUFREAD_SRC="$SCRIPT_DIR/macos-bufread" # belge bayt önbelleği (common.ac) tamponlu okuma — büyük UDF açılış donması
ZEMBEREK_SRC="$SCRIPT_DIR/macos-zemberek" # yazım denetimi kapalıyken Zemberek sözlüğünü açılışta yükleme
BGIMG_SRC="$SCRIPT_DIR/macos-bgimage" # sayfa arka plan resmi (antet) önbellekli hızlı çizim
FOP_SUP="/System/Library/Fonts/Supplemental"   # macOS Arial/Times New Roman (tam Unicode)
ICONS="${ICONS:-1}"           # 1=açık (varsayılan; modern ikon override + HiDPI yükleyici yaması) | 0=kapalı
FOPFONTS="${FOPFONTS:-1}"     # 1=açık (varsayılan; PDF Türkçe harf düzeltmesi) | 0=kapalı
FILEDIALOG="${FILEDIALOG:-1}" # 1=açık (varsayılan; native macOS dosya pencereleri) | 0=kapalı
IMGFULL="${IMGFULL:-1}"  # 1=açık (varsayılan; satır-içi imaj tam-çözünürlük, bulanıklık yaması) | 0=kapalı
PASTEIMG="${PASTEIMG:-1}" # 1=açık (varsayılan; panodan imaj yapıştırma macOS düzeltmesi) | 0=kapalı
IMGRESIZE="${IMGRESIZE:-1}" # 1=açık (varsayılan; imajı köşe tutamaçlarıyla boyutlandırma) | 0=kapalı
SKIN="${SKIN:-1}"       # 1=açık (varsayılan; modern düz Substance skin + Flamingo şerit + font + teal arka plan nötr gri) | 0=kapalı
LIVETOGGLE="${LIVETOGGLE:-1}" # 1=açık (varsayılan; Otomatik Büyük Harf vb. toggle'lar restart'sız etkin) | 0=kapalı
ANTET="${ANTET:-1}" # 1=açık (varsayılan; Antetlerim bölümü + sayfaya sığdırma) | 0=kapalı
TEXTREPLACE="${TEXTREPLACE:-1}" # 1=açık (varsayılan; macOS Metin Değiştirme kısayolları UDE'de) | 0=kapalı
PASTERICH="${PASTERICH:-1}" # 1=açık (varsayılan; harici stilli yapıştırma — Word/tarayıcı/PDF→UDE) | 0=kapalı
PLAINPASTE="${PLAINPASTE:-1}" # 1=açık (varsayılan; Formatsız Yapıştır ⌘⇧V + sağ tık; PASTERICH'e bağlı) | 0=kapalı
CARETFIX="${CARETFIX:-1}" # 1=açık (varsayılan; metin imleci temiz 1px çizim, harf gövdesine binmez) | 0=kapalı
PDFFRESH="${PDFFRESH:-1}" # 1=açık (varsayılan; "PDF Olarak Kaydet" canlı belgeden taze serialize — "önce Kaydet" gereksinimi kalkar) | 0=kapalı
LINESPACING="${LINESPACING:-1}" # 1=açık (varsayılan; Giriş>Paragraf satır aralığı menüsüne 1.5 eklenir — satıcı unutmuş) | 0=kapalı
IMGFIX="${IMGFIX:-1}" # 1=açık (varsayılan; okunamayan görselde Türkçe uyarı + eklenen görsel sayfaya sığar) | 0=kapalı
BUFREAD="${BUFREAD:-1}" # 1=açık (varsayılan; büyük UDF açılışında bayt-bayt okuma donması giderilir) | 0=kapalı
BGIMG="${BGIMG:-1}" # 1=açık (varsayılan; arka plan resmi/antet bir kez ölçeklenip önbellekten çizilir — her tuşta ~100 ms bicubic kalkar) | 0=kapalı
ZEMBEREKLAZY="${ZEMBEREKLAZY:-1}" # 1=açık (varsayılan; Kelime Denetimi kapalıyken açılışta ~0,4 s Zemberek yüklemesi atlanır + sağ tık önerisi paylaşılan sözlüğü kullanır) | 0=kapalı

APP_NAME="Uyap Doküman Editörü"     # görünen ad
APP="$BUILD/$APP_NAME.app"
ASCII_NAME="UyapDokumanEditoru"     # executable/CFBundleExecutable (ASCII şart, codesign)
BUNDLE_ID="tr.gov.uyap.editor"
MAIN_CLASS="tr.com.havelsan.uyap.system.editor.common.WPAppManager"

# UDE paketi SABİT bir URL değildir: her sürümde dosya adı değişir (tarih kodlu).
# Bu yüzden URL'yi resmî indirme sayfasından dinamik çözeriz (resolve_ude_url).
# UDE_URL elle verilirse (env) o kullanılır, sayfa hiç sorgulanmaz.
UDE_URL="${UDE_URL:-}"
UDE_ZIP="${UDE_ZIP:-$DOWNLOADS/ude.zip}"
# MAC paketinin (uyapdokumaneditoru*.zip) listelendiği resmî sayfa.
UDE_DOWNLOAD_PAGE="${UDE_DOWNLOAD_PAGE:-https://www.uyap.gov.tr/Uyap-Editor}"
# UDE'nin kendisinin sürüm kontrolü yaptığı uç nokta. Yanıtın
# 'Content-Disposition: filename="X.Y.Z.release"' header'ından güncel sürümü verir.
UDE_UPDATE_ENDPOINT="${UDE_UPDATE_ENDPOINT:-http://editor.uyap.gov.tr/editorUpdaterYeni}"

SQLITE_VER="${SQLITE_VER:-3.46.1.3}"
SQLITE_JAR="$VENDOR/sqlite-jdbc-$SQLITE_VER.jar"
SQLITE_URL="https://repo1.maven.org/maven2/org/xerial/sqlite-jdbc/$SQLITE_VER/sqlite-jdbc-$SQLITE_VER.jar"

# Hedef mimari otomatik algılanır (Apple Silicon=arm64, Intel=x86_64). Build çalıştığı
# Mac'in mimarisi için üretir. JH_ARCH=java_home -a, AZUL_ARCH=Azul metadata arch,
# SQLITE_ARCH=jar içindeki Mac/<arch>/libsqlitejdbc.dylib alt yolu. (die() henüz
# tanımlı değil; bu yüzden hatayı inline basıyoruz.)
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
	arm64)  AZUL_ARCH=aarch64; JH_ARCH=arm64;  SQLITE_ARCH=aarch64 ;;
	x86_64) AZUL_ARCH=x64;     JH_ARCH=x86_64; SQLITE_ARCH=x86_64 ;;
	*) printf '\033[31m✗ Desteklenmeyen mimari: %s\033[0m\n' "$HOST_ARCH" >&2; exit 1 ;;
esac

# Gömülecek Java 11 (runtime). 'jdk' hedefi Azul Zulu 11'i kurar.
JDK11_DEST="$HOME/Library/Java/JavaVirtualMachines/zulu-11-$JH_ARCH.jdk"
# jpackage + shim derlemesi için 17+ JDK. 'jpackage-jdk' Zulu 21 kurar.
JDK21_DEST="$HOME/Library/Java/JavaVirtualMachines/zulu-21-$JH_ARCH.jdk"

# Ağ indirmeleri için sağlamlaştırma. UYAP/adalet devlet sunucuları ve bazı CDN'ler
# arada HTTP/2 akışını yarıda kapatıyor ("HTTP/2 stream not closed cleanly:
# INTERNAL_ERROR"). --http1.1 bu hatayı kökten engeller; --retry geçici kesintileri
# toparlar. Tüm curl indirmelerinde "${CURL_NET[@]}" kullanılır.
CURL_NET=(--http1.1 --retry 5 --retry-delay 2 --connect-timeout 30)

# Kurulu JDK'leri listeleyen macOS aracı. Değişken üzerinden çağrılır ki
# tests/jdk-select-test.sh saplama (stub) ile JDK seçimini test edebilsin.
JAVA_HOME_TOOL="${JAVA_HOME_TOOL:-/usr/libexec/java_home}"

c_ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
c_info() { printf '\033[36m▸\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m!\033[0m %s\n' "$*"; }
c_err()  { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; }
die()    { c_err "$*"; exit 1; }

# `java -version` çıktısının sağlayıcı satırı (2. satır), ör.
#   Zulu:   OpenJDK Runtime Environment Zulu11.86+16-CA (build 11.0.32+1-LTS)
#   Oracle: Java(TM) SE Runtime Environment 18.9 (build 11.0.24+7-LTS-271)
jvm_desc() {  # $1=JAVA_HOME
	"$1/bin/java" -version 2>&1 | sed -n '2p' | sed 's/^[[:space:]]*//'
}

# Gömülmeye uygun dağıtım mı? Oracle JDK 11 (aarch64) GÖMÜLDÜĞÜNDE üretilen .app
# açılıştan ~0,3 sn sonra SIGSEGV ile çöküyor (issue #7: StubRoutines::
# jbyte_disjoint_arraycopy, 4/4 tekrarlanabilir; AYNI jar'lar + AYNI launcher Zulu 11
# runtime'ıyla sorunsuz açılıyor). Oracle dağıtımı "java version" + "Java(TM) SE
# Runtime Environment" basar, OpenJDK derlemeleri (Zulu, Temurin, Corretto…)
# çıktının her yerinde "OpenJDK" geçirir → makinede hazır bulunan JDK yalnız
# OpenJDK derlemesiyse kabul edilir, değilse Zulu indirilir.
# UDE_ALLOW_ANY_JDK=1 denetimi kapatır (kendi sorumluluğunuzda).
jvm_is_openjdk() {  # $1=JAVA_HOME
	[ "${UDE_ALLOW_ANY_JDK:-0}" = "1" ] && return 0
	"$1/bin/java" -version 2>&1 | grep -qi 'openjdk'
}

# java_home'un bulduğu, gerçekten istenen major sürüm (java_home yanlış sürüm
# döndürebiliyor → -version ile doğrulanır). Sağlayıcı denetimi YAPMAZ.
jhome_any() {  # $1=major
	local h; h="$("$JAVA_HOME_TOOL" -v "$1" -a "$JH_ARCH" 2>/dev/null || true)"
	if [ -n "$h" ] && "$h/bin/java" -version 2>&1 | grep -q "version \"$1"; then echo "$h"; fi
	return 0
}

# Gömülecek runtime: önce bizim kurduğumuz Zulu, yoksa makinedeki UYGUN JDK.
jhome() {  # $1=major  $2=hedef .jdk
	if [ -x "$2/Contents/Home/bin/java" ]; then echo "$2/Contents/Home"; return 0; fi
	local h; h="$(jhome_any "$1")"
	if [ -n "$h" ] && jvm_is_openjdk "$h"; then echo "$h"; fi
	return 0
}
jdk11_home() { jhome 11 "$JDK11_DEST"; }

# Makinede Java 11 var ama gömülmeye uygun değil (Oracle) → nedenini yaz.
jdk11_rejected() {
	if [ -z "$(jdk11_home)" ]; then
		local h; h="$(jhome_any 11)"
		if [ -n "$h" ]; then
			c_warn "Makinedeki Java 11 gömülmeye uygun değil: $h"
			c_warn "  $(jvm_desc "$h")"
			c_warn "  Oracle JDK 11 gömülen .app açılışta SIGSEGV ile çöküyor (issue #7) → Azul Zulu 11 gerekli."
			c_warn "  Yine de bu runtime'ı kullanmak isterseniz: UDE_ALLOW_ANY_JDK=1 (önerilmez)."
		fi
	fi
	return 0
}

find_jpackage() {
	local v jh
	for v in 25 24 23 22 21 20 19 18 17; do
		jh="$(/usr/libexec/java_home -v "$v" -a "$JH_ARCH" 2>/dev/null || true)"
		[ -n "$jh" ] && [ -x "$jh/bin/jpackage" ] && { echo "$jh/bin/jpackage"; return 0; }
	done
	local home
	for home in $(/usr/libexec/java_home -V 2>&1 | grep -oE '/[^ ]+/Contents/Home' | sort -u); do
		[ -x "$home/bin/jpackage" ] && { echo "$home/bin/jpackage"; return 0; }
	done
	return 1
}
javac17() {  # jpackage JDK'sının javac'ı (shim'i --release 11 derler)
	local jp; jp="$(find_jpackage)" || return 1
	echo "$(dirname "$jp")/javac"
}
java17() {  # jpackage JDK'sının java'sı (build-time patcher'ları çalıştırır)
	local jp; jp="$(find_jpackage)" || return 1
	echo "$(dirname "$jp")/java"
}
icon_deps() {  # Javassist (build-time ikon yükleyici yaması için)
	mkdir -p "$SCRIPT_DIR/lib"
	local jvs="$SCRIPT_DIR/lib/javassist-3.30.2-GA.jar"
	[ -s "$jvs" ] || curl -fsSL "${CURL_NET[@]}" -o "$jvs" https://repo1.maven.org/maven2/org/javassist/javassist/3.30.2-GA/javassist-3.30.2-GA.jar || die "javassist indirilemedi."
	echo "$jvs"
}

install_zulu() {  # $1=java_version  $2=hedef .jdk
	c_info "Azul Zulu $1 ($AZUL_ARCH) indiriliyor…"
	# NOT: Azul metadata v1 uçnoktası "features=" parametresini YOK SAYAR (ölçüldü:
	# features=shenandoah, features=fx ve uydurma bir features=zzz aynı paketi döndürüyor)
	# → belirli bir GC/özelliği indirme anında garanti etmenin yolu yok. Garanti package()
	# içindeki runtime testiyle sağlanır (Shenandoah desteklenmiyorsa bayrak hiç eklenmez).
	local url
	url="$(curl -s "${CURL_NET[@]}" "https://api.azul.com/metadata/v1/zulu/packages/?java_version=$1&os=macos&arch=$AZUL_ARCH&archive_type=tar.gz&java_package_type=jdk&javafx_bundled=false&latest=true&release_status=ga&availability_types=CA&page=1&page_size=1" \
		| /usr/bin/python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["download_url"])')"
	[ -n "$url" ] || die "Zulu $1 URL'si alınamadı."
	mkdir -p "$DOWNLOADS"; local tmp="$DOWNLOADS/zulu$1.tgz"
	curl -fSL "${CURL_NET[@]}" -o "$tmp" "$url"
	gzip -t "$tmp" 2>/dev/null || die "Zulu $1 indirme bozuk."
	local stage; stage="$(mktemp -d)"; tar xzf "$tmp" -C "$stage"
	local b; b="$(find "$stage" -maxdepth 1 -type d -name 'zulu*' | head -1)"
	[ -n "$b" ] || die "Zulu $1 arşiv yapısı farklı."
	mkdir -p "$(dirname "$2")"; rm -rf "$2"; mv "$b" "$2"; rm -rf "$stage"
}

# ----- Hedefler -----

check_deps() {
	c_info "Ön koşullar denetleniyor…"
	local t
	for t in curl unzip zip codesign plutil; do
		command -v "$t" >/dev/null 2>&1 || die "Gerekli araç yok: $t"
	done
	c_ok "Araçlar mevcut"
	local ok=0
	local rt11; rt11="$(jdk11_home)"
	if [ -n "$rt11" ]; then
		c_ok "$JH_ARCH Java 11 (gömülecek runtime): $rt11"
		c_info "  sağlayıcı: $(jvm_desc "$rt11")"
	else
		jdk11_rejected
		c_warn "$JH_ARCH Java 11 YOK → scripts/build.sh jdk"; ok=1
	fi
	if jp="$(find_jpackage)"; then c_ok "jpackage: $jp"; else c_warn "jpackage'lı 17+ JDK YOK → scripts/build.sh jpackage-jdk"; ok=1; fi
	return $ok
}

jdk() {
	local h; h="$(jdk11_home)"
	[ -n "$h" ] && { c_ok "$JH_ARCH Java 11 zaten kurulu: $h"; c_info "  sağlayıcı: $(jvm_desc "$h")"; return 0; }
	jdk11_rejected
	install_zulu 11 "$JDK11_DEST"
	h="$(jdk11_home)"; [ -n "$h" ] || die "Java 11 kurulum sonrası görünmüyor."
	c_ok "Kuruldu: $JDK11_DEST"; c_info "  sağlayıcı: $(jvm_desc "$h")"
}

jpackage_jdk() {
	find_jpackage >/dev/null 2>&1 && { c_ok "jpackage zaten var."; return 0; }
	install_zulu 21 "$JDK21_DEST"
	find_jpackage >/dev/null 2>&1 && c_ok "jpackage hazır." || die "jpackage bulunamadı."
}

# UDE'nin kendi sürüm kontrol uç noktasından güncel sürümü okur (ör. 5.4.17).
# Sadece bilgi/çapraz-doğrulama amaçlıdır; başarısız olursa boş döner (build durmaz).
latest_ude_version() {
	curl -fsSL -m 20 -I "$UDE_UPDATE_ENDPOINT" 2>/dev/null \
		| tr -d '\r' \
		| sed -n 's/.*filename="\{0,1\}\([0-9][0-9.]*\)\.release"\{0,1\}.*/\1/p' \
		| head -1
}

# Resmî indirme sayfasından güncel MAC (Apple Silicon) paketinin URL'sini çözer.
# 2026-08 / 5.4.19: satıcı adlandırmayı değiştirdi —
#   eski: .../uyapdokumaneditoru…zip  (tek MAC paketi, küçük harf)
#   yeni: .../UyapDokumanEditoru-AppleSilicon-5.4.19.zip  +  …-Intel-5.4.19.zip
# Bu yüzden arama büyük/küçük harf DUYARSIZ ve Intel paketi elenir.
resolve_ude_url() {
	[ -n "$UDE_URL" ] && { echo "$UDE_URL"; return 0; }
	c_info "Güncel MAC paketi çözülüyor: $UDE_DOWNLOAD_PAGE" >&2
	local links href
	links="$(curl -fsSL "${CURL_NET[@]}" -m 30 "$UDE_DOWNLOAD_PAGE" 2>/dev/null \
		| grep -aoiE '(https?:)?//rayp\.adalet\.gov\.tr/[^"'"'"' >]*uyapdokumaneditoru[^"'"'"' >]*\.zip')"
	# Önce açıkça Apple Silicon; yoksa Intel/x86 OLMAYAN ilk MAC paketi (eski tek-paket düzeni).
	href="$(printf '%s\n' "$links" | grep -iE 'applesilicon|arm64|aarch64' | head -1)"
	[ -n "$href" ] || href="$(printf '%s\n' "$links" | grep -ivE 'intel|x86|x64|amd64' | head -1)"
	[ -n "$href" ] || die "Güncel MAC paketi indirme sayfasında bulunamadı (sayfa yapısı değişmiş olabilir). UDE_URL ile elle verebilirsiniz."
	case "$href" in
		//*)  href="https:$href" ;;
		http*) ;;
	esac
	echo "$href"
}

# Büyük satıcı paketini (≈80MB) kesintiye dayanıklı indirir. UYAP/adalet sunucusu
# aktarımı yarıda "Connection reset by peer" (curl 56) ile kesebiliyor; curl'ün
# kendi --retry'ı bu hatayı GEÇİCİ saymaz ve hiç yeniden denemez. Burada her deneme
# .part dosyasının kaldığı yerden (-C -) sürer; .part'ın hangi URL'ye ait olduğu
# "$out.url"e damgalanır → komut yeniden çalıştırılınca da devam edilir, başka
# sürümün yarım dosyası ise atılır. Sunucu aralık (Range) desteklemezse (curl 33)
# ya da .part zaten tamsa (416 → curl 22) baştan indirilir.
fetch_resumable() {
	local url="$1" out="$2" tries="${UDE_DL_TRIES:-8}" i=1 rc
	if [ -f "$out" ] && [ "$(cat "$out.url" 2>/dev/null)" != "$url" ]; then
		rm -f "$out"
	fi
	printf '%s\n' "$url" > "$out.url"
	while :; do
		if [ -s "$out" ]; then
			c_info "Kaldığı yerden sürüyor ($(du -h "$out" | cut -f1) indirilmişti; deneme $i/$tries)."
		fi
		rc=0
		curl -fL --http1.1 --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
			-C - -o "$out" "$url" || rc=$?
		[ "$rc" -eq 0 ] && return 0
		case "$rc" in
			33|22) rm -f "$out" ;;  # Range desteklenmiyor / 416: baştan al
		esac
		[ "$i" -ge "$tries" ] && return "$rc"
		c_warn "İndirme kesildi (curl $rc); $((i * 3)) sn sonra yeniden denenecek."
		sleep $((i * 3))
		i=$((i + 1))
	done
}

download() {
	c_info "Kaynak paket hazırlanıyor…"
	mkdir -p "$DOWNLOADS" "$BUILD"
	# Önbellek SÜRÜM-duyarlıdır: indirilen paketin URL'si damgalanır; sayfadaki güncel
	# paket URL'si değişmişse (yeni UDE sürümü) eski zip atılır. Aksi halde "güncelle"
	# diye komutu tekrar çalıştıran kullanıcı sessizce eski sürümü yeniden paketlerdi.
	local stamp="$DOWNLOADS/ude.url" url=""
	if [ -s "$UDE_ZIP" ]; then
		# Ağ/sayfa yoksa boş kalsın → önbellekle devam. resolve_ude_url içindeki die
		# alt kabuğu ANINDA sonlandırır ("… || true" içeride İŞLEMEZ) → atamanın
		# çıkış kodunu DIŞARIDA yakala, yoksa set -e build'i sessizce düşürür.
		url="$(resolve_ude_url 2>/dev/null)" || url=""
		if [ -n "$url" ] && [ "$url" != "$(cat "$stamp" 2>/dev/null)" ]; then
			c_info "Yeni UDE paketi bulundu; önbellek yenileniyor."
			rm -f "$UDE_ZIP"
		fi
	fi
	if [ -s "$UDE_ZIP" ]; then
		c_ok "Önbellekten: $UDE_ZIP ($(du -h "$UDE_ZIP" | cut -f1))"
	else
		local lv; lv="$(latest_ude_version)"
		[ -n "$lv" ] && c_info "UDE'nin bildirdiği güncel sürüm: $lv"
		[ -n "$url" ] || url="$(resolve_ude_url)"
		UDE_URL="$url"
		c_info "İndiriliyor: $UDE_URL"
		# Önce .part'a indir, zip bütünlüğünü doğrula, sonra taşı. Böylece HTTP/2 akış
		# kesilmesi yarım bir dosya bırakırsa, sonraki çalıştırma onu "önbellek" sanıp
		# bozuk zip ile devam etmez.
		local tmp="$UDE_ZIP.part"
		fetch_resumable "$UDE_URL" "$tmp" \
			|| die "MAC paketi indirilemedi (ağ/sunucu hatası olabilir). Komutu tekrar çalıştırın; indirme kaldığı yerden sürer."
		rm -f "$tmp.url"
		unzip -tq "$tmp" >/dev/null 2>&1 \
			|| { rm -f "$tmp"; die "İndirilen paket bozuk (indirme yarıda kalmış olabilir). Komutu tekrar çalıştırın."; }
		mv -f "$tmp" "$UDE_ZIP"
		printf '%s\n' "$UDE_URL" > "$stamp"
	fi
	rm -rf "$SRC_APP_DIR"; mkdir -p "$SRC_APP_DIR"
	local stage; stage="$(mktemp -d)"
	# 5.4.19'dan itibaren paket kendi zulu-8.jre'sini de taşıyor (~180MB); biz
	# kendi Java 11 runtime'ımızla paketlediğimiz için PlugIns'i hiç açmayız.
	( cd "$stage" && unzip -q "$UDE_ZIP" -x '*/Contents/PlugIns/*' )
	local src; src="$(find "$stage" -maxdepth 1 -type d -name '*.app' | head -1)"
	[ -n "$src" ] || die "Zip içinde .app yok."
	cp -R "$src" "$SRC_APP_DIR/app"; rm -rf "$stage"
	find "$SRC_APP_DIR" -name '._*' -delete 2>/dev/null || true
	merge_editor_jars "$SRC_APP_DIR/app"
	[ -s "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ] || die "editor-app.jar yok."
	# Hangi UDE sürümünü paketlediğimiz GÖRÜNÜR olsun: "güncelleme gelmiyor, eski
	# sürümde kalıyorum" tipi durumlar (bayat önbellek / bayat kaynak kod) sessizce
	# geçmesin. Sürüm satıcı paketinin kendi Info.plist'inden okunur.
	local pkg_ver; pkg_ver="$(plutil -extract CFBundleVersion raw "$SRC_APP_DIR/app/Contents/Info.plist" 2>/dev/null || true)"
	[ -n "$pkg_ver" ] && c_ok "Kaynak açıldı (UDE sürümü: $pkg_ver)." || c_ok "Kaynak açıldı."
	# Satıcının sürüm uç noktası okunabildiyse (yalnız taze indirmede sorulur) sapmayı
	# bildir. Karşılaştırma ÖNEK toleranslıdır: paket "5.4.20.1", uç nokta "5.4.20"
	# diyebilir — bu sapma değildir.
	case "$pkg_ver" in
		"${lv:-$pkg_ver}"*) ;;
		*) if ver_gt "$pkg_ver" "$lv"; then
			   # Satıcının indirme sayfası güncelleme uç noktasından ÖNCE yenilenebiliyor
			   # (5.4.21 sayfada / 5.4.20 uç noktada) — paket daha yeni, sorun yok.
			   c_info "Paketlenen UDE sürümü ($pkg_ver), satıcının güncelleme uç noktasından ($lv) daha yeni; sorun değil."
		   else
			   c_warn "Paketlenen UDE sürümü ($pkg_ver), satıcının bildirdiği güncel sürümden (${lv:-?}) ESKİ."
			   c_warn "  Önbelleği temizleyip yeniden deneyin:  rm -f \"$UDE_ZIP\""
		   fi ;;
	esac
}

# 5.4.19'dan itibaren satıcı tek "editor-app.jar"ı yediye böldü (Info.plist
# JVMClassPath: editor_laf, editor_lib, editor_lib2, editor_utility, jai_hvl,
# jdom, updater). Tüm yamalarımız tek jar varsayar → sınıf yolu SIRASIYLA
# (ilk gelen kazanır = JVM'in kendi davranışı) yeniden birleştirip
# editor-app.jar üretiriz. Kontrol edildi (5.4.19): jar'lar imzasız,
# META-INF/services dosyaları çakışmıyor, çakışan tek şey commons-io kopyası.
# Sınıf adları 5.4.17 ile birebir aynı → obfuscate hedefler değişmedi.
merge_editor_jars() {
	local app="$1"; local java="$app/Contents/Java"
	[ -s "$java/editor-app.jar" ] && return 0
	local order others j
	order="$(plutil -extract JVMClassPath json -o - "$app/Contents/Info.plist" 2>/dev/null \
		| sed 's/\\\//\//g' | tr ',' '\n' \
		| sed -n 's|.*Contents/Java/\([A-Za-z0-9_.-]*\.jar\).*|\1|p')"
	[ -n "$order" ] || order="editor_laf.jar editor_lib.jar editor_lib2.jar editor_utility.jar jai_hvl.jar jdom.jar updater.jar"
	# Info.plist'te anılmayan jar kalırsa (satıcı yeni jar eklerse) sona ekle.
	others=""
	for j in "$java"/*.jar; do
		[ -e "$j" ] || continue
		case " $(printf '%s ' $order)" in *" $(basename "$j") "*) ;; *) others="$others $(basename "$j")" ;; esac
	done
	local list; list="$(printf '%s ' $order $others)"
	c_info "editor-app.jar birleştiriliyor:$(printf ' %s' $list)"
	# KRİTİK: zip→zip birleştirilir, diske AÇILMAZ — macOS dosya sistemi büyük/küçük
	# harf duyarsız, obfuscate adlarda 889 çakışma var (kx/kX) → unzip 846 sınıfı
	# sessizce yerdi (ölçüldü). Ayrıntı: scripts/merge-jars.py
	local args=() n
	for j in $list; do [ -s "$java/$j" ] && args+=("$java/$j"); done
	n="$(/usr/bin/python3 "$ROOT/scripts/merge-jars.py" "$java/editor-app.jar.part" \
		"$MAIN_CLASS" ${args[@]+"${args[@]}"})" || die "editor-app.jar birleştirilemedi."
	mv -f "$java/editor-app.jar.part" "$java/editor-app.jar"
	for j in $list; do [ "$j" = "editor-app.jar" ] || rm -f "$java/$j"; done
	c_info "birleşik giriş sayısı: $n"
	c_ok "editor-app.jar hazır ($(du -h "$java/editor-app.jar" | cut -f1))"
}

deps() {
	c_info "sqlite-jdbc $SQLITE_VER hazırlanıyor…"
	mkdir -p "$VENDOR"
	[ -s "$SQLITE_JAR" ] || curl -fsSL "${CURL_NET[@]}" -o "$SQLITE_JAR" "$SQLITE_URL"
	unzip -l "$SQLITE_JAR" | grep "Mac/$SQLITE_ARCH/libsqlitejdbc.dylib" >/dev/null || die "$SQLITE_ARCH dylib yok."
	c_ok "sqlite-jdbc hazır"
}

shim() {
	c_info "eawt-shim derleniyor (Java 11 com.apple.eawt yerine geçer)…"
	local jc; jc="$(javac17)" || die "Derleyici (jpackage JDK) yok → scripts/build.sh jpackage-jdk"
	rm -rf "$BUILD/_shim"; mkdir -p "$BUILD/_shim"
	"$jc" --release 11 -d "$BUILD/_shim" $(find "$SHIM_SRC" -name '*.java') \
		|| die "eawt-shim derlenemedi."
	c_ok "eawt-shim derlendi ($(find "$BUILD/_shim" -name '*.class' | wc -l | tr -d ' ') sınıf)"
}

# ver_gt A B: A sürümü B'den büyükse 0 (nokta ayrımlı sayısal karşılaştırma).
ver_gt() {
	[ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
	awk -v a="$1" -v b="$2" 'BEGIN{n=split(a,x,".");m=split(b,y,".");k=(n>m?n:m);
		for(i=1;i<=k;i++){p=x[i]+0;q=y[i]+0;if(p>q)exit 0;if(p<q)exit 1}exit 1}'
}

textkeys() {
	c_info "macOS metin kısayolları javaagent'ı derleniyor (Option+Delete vb.)…"
	local jc; jc="$(javac17)" || die "Derleyici (jpackage JDK) yok → scripts/build.sh jpackage-jdk"
	rm -rf "$BUILD/_textkeys"; mkdir -p "$BUILD/_textkeys"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_textkeys" $(find "$TEXTKEYS_SRC" -name '*.java') \
		|| die "macos-textkeys derlenemedi."
	c_ok "macos-textkeys derlendi ($(find "$BUILD/_textkeys" -name '*.class' | wc -l | tr -d ' ') sınıf)"
	# Native diyalog (NSSavePanel) pano kısayolları: dosya adı kutusunda Cmd+V.
	# Panel AWT'nin dışında → Java'dan çözülemez; agent bu dylib'i System.load eder.
	c_info "native diyalog kısayolları dylib'i derleniyor (NSSavePanel Cmd+V)…"
	command -v clang >/dev/null 2>&1 || die "clang yok (xcode-select --install)."
	# SDK, seçili araç setinin (xcode-select) KENDİ SDK'sı olmalı: clang varsayılan olarak
	# diskteki EN YENİ SDK'yı seçiyor (ör. güncel CLT'nin macOS 27 SDK'sı); Xcode'un daha
	# eski linker'ı o SDK'nın tbd hedeflerini (arm64e.x1) tanımayıp "unknown architecture"
	# ile düşüyor (CLT/Xcode sürüm kayması, 2026-09). xcrun --sdk macosx eşleşen SDK'yı verir.
	# Sonra yedekler: bazı kullanıcılarda CLT YARIM kurulu/bozuk (MacOSX.sdk içinde
	# Foundation/NSCoder.h yok → "file not found", 2026-10). Diğer kurulu SDK'lar
	# (en yeniden eskiye) ve en son -isysroot'suz clang denenir; ilk başarılı kazanır.
	local out="$BUILD/_textkeys/libnativedialogkeys.dylib" src="$TEXTKEYS_SRC/native/NativeDialogKeys.m"
	local first; first="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
	local cands=() seen=" " c r log="$BUILD/_textkeys/clang.log"
	for c in "$first" \
		$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX*.sdk 2>/dev/null | sort -r) \
		$(ls -d "$(xcode-select -p 2>/dev/null)"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.sdk 2>/dev/null | sort -r); do
		[ -n "$c" ] && [ -d "$c" ] || continue
		r="$(cd "$c" 2>/dev/null && pwd -P)" || continue
		case "$seen" in *" $r "*) continue ;; esac
		seen="$seen$r "; cands+=("$c")
	done
	local ok=""
	for c in ${cands[@]+"${cands[@]}"} ""; do
		if clang -dynamiclib ${c:+-isysroot "$c"} -framework Cocoa -o "$out" "$src" >"$log" 2>&1; then
			ok=1; [ "$c" = "$first" ] || c_warn "Varsayılan SDK ile derlenemedi; yedek kullanıldı: ${c:-clang varsayılanı}"
			break
		fi
		c_warn "SDK başarısız: ${c:-clang varsayılanı}"
	done
	if [ -z "$ok" ]; then
		cat "$log" >&2
		c_warn "Command Line Tools kurulumu bozuk görünüyor (SDK başlık dosyaları eksik). Onarmak için:"
		c_warn "  sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install"
		die "NativeDialogKeys derlenemedi."
	fi
	c_ok "libnativedialogkeys.dylib derlendi"
}

zoom() {
	c_info "macOS trackpad zoom javaagent'ı derleniyor (Cmd+iki parmak)…"
	local jc; jc="$(javac17)" || die "Derleyici (jpackage JDK) yok → scripts/build.sh jpackage-jdk"
	rm -rf "$BUILD/_zoom"; mkdir -p "$BUILD/_zoom"
	"$jc" --release 11 -d "$BUILD/_zoom" $(find "$ZOOM_SRC" -name '*.java') \
		|| die "macos-zoom derlenemedi."
	c_ok "macos-zoom derlendi ($(find "$BUILD/_zoom" -name '*.class' | wc -l | tr -d ' ') sınıf)"
}

lookagent() {  # SKIN=1 görünüm agent'ı: bütünleşik başlık çubuğu + durum çubuğu temizliği
	[ "$SKIN" = "1" ] || { c_info "[lookagent] SKIN=0, atlandı."; rm -rf "$BUILD/_lookagent"; return 0; }
	c_info "macOS görünüm javaagent'ı derleniyor (bütünleşik başlık + WebMemoryBar)…"
	local jc; jc="$(javac17)" || die "Derleyici (jpackage JDK) yok → scripts/build.sh jpackage-jdk"
	rm -rf "$BUILD/_lookagent"; mkdir -p "$BUILD/_lookagent"
	"$jc" --release 11 -d "$BUILD/_lookagent" "$SKIN_SRC/agent/macoslook/MacLook.java" \
		|| die "macoslook derlenemedi."
	c_ok "macoslook derlendi."
}

apply_icons() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$ICONS" = "1" ] || return 0
	c_info "[icons] modern ikon override + HiDPI yükleyici yaması…"
	# 1) override asset'leri jar'a enjekte et (UDE resource yoluyla)
	if [ -d "$ICONS_SRC/overrides" ] && [ -n "$(find "$ICONS_SRC/overrides" -type f ! -name '.*' 2>/dev/null)" ]; then
		( cd "$ICONS_SRC/overrides" && zip -q -r "$JAR" . -x '.*' )
		c_ok "[icons] override asset'leri enjekte edildi ($(find "$ICONS_SRC/overrides" -name '*.png' | wc -l | tr -d ' ') png)."
	fi
	# 2) Utils.b(String) yükleyicisini multi-resolution'a çevir (Javassist)
	local jvs jc jr; jvs="$(icon_deps)"; jc="$(javac17)" || die "[icons] javac yok"; jr="$(java17)" || die "[icons] java yok"
	rm -rf "$BUILD/_iconpatch"; mkdir -p "$BUILD/_iconpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_iconpatch" "$ICONS_SRC/IconLoaderPatch.java" || die "[icons] patcher derlenemedi."
	"$jr" -cp "$BUILD/_iconpatch:$jvs" IconLoaderPatch "$JAR" "$BUILD/_iconpatch/out" || die "[icons] patcher çalışmadı."
	( cd "$BUILD/_iconpatch/out" && zip -q -r "$JAR" . -x '.*' )
	c_ok "[icons] yamalar uygulandı (Utils.b multi-res + disabled soluklaştırma)."
}

apply_fop_fonts() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$FOPFONTS" = "1" ] || return 0
	# İdempotans: zaten yamalıysa tekrar sarma (b/a newInstance çift sarılmasın)
	unzip -l "$JAR" 2>/dev/null | grep -q 'macosfop/FopFonts.class' && { c_ok "[fop] zaten yamalı, atlandı."; return 0; }
	c_info "[fop] PDF Türkçe harf yaması (FOP setUserConfig + gömülü Arial/Times)…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[fop] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[fop] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ikon yamasıyla ortak)

	# 1) macOS sistem fontlarından FOP metrik XML'leri üret (TTFReader jar içinde)
	local fdir="$BUILD/_fopfonts"; rm -rf "$fdir"; mkdir -p "$fdir"
	#       çıktı.xml                 Supplemental TTF adı
	local map="
arial.xml:Arial.ttf
arial-bold.xml:Arial Bold.ttf
arial-italic.xml:Arial Italic.ttf
arial-bolditalic.xml:Arial Bold Italic.ttf
times.xml:Times New Roman.ttf
times-bold.xml:Times New Roman Bold.ttf
times-italic.xml:Times New Roman Italic.ttf
times-bolditalic.xml:Times New Roman Bold Italic.ttf"
	local line out ttf
	while IFS= read -r line; do
		[ -z "$line" ] && continue
		out="${line%%:*}"; ttf="$FOP_SUP/${line#*:}"
		[ -f "$ttf" ] || { c_warn "[fop] sistem fontu yok: $ttf (atlandı)"; continue; }
		"$jr" -cp "$JAR" org.apache.fop.fonts.apps.TTFReader "$ttf" "$fdir/$out" >/dev/null 2>&1 \
			|| c_warn "[fop] metrik üretilemedi: $out"
	done <<< "$map"
	if [ -z "$(ls "$fdir"/*.xml 2>/dev/null)" ]; then
		# Build makinesinde sistem fontları yoksa (bazı CI runner'ları) repodaki
		# hazır metrikleri kullan. Gömme yine çalışma zamanında KULLANICININ
		# /System/Library/Fonts/Supplemental fontlarıyla yapılır; metrik yalnız genişlik içindir.
		if [ -n "$(ls "$FOP_SRC/fopfonts/"*.xml 2>/dev/null)" ]; then
			cp "$FOP_SRC/fopfonts/"*.xml "$fdir/" && c_warn "[fop] sistem fontu üretilemedi; repodaki hazır metrikler kullanıldı."
		else
			c_warn "[fop] metrik yok (ne üretildi ne repoda); yama atlandı."; return 0
		fi
	fi
	c_ok "[fop] $(ls "$fdir"/*.xml | wc -l | tr -d ' ') sistem font metriği hazır."

	# 1b) Gömülü yedek font: Liberation Serif/Sans (OFL; Times/Arial metrik-uyumlu, tam Türkçe).
	#     Sistemde Times/Arial OLMAYAN Mac'lerde kullanılır (hibrit). TTF'ler pakete konur,
	#     metrikleri buradan üretilir → metrik gömülen TTF ile birebir eşleşir.
	local libmap="
LiberationSerif-Regular.ttf:libserif.xml
LiberationSerif-Bold.ttf:libserif-bold.xml
LiberationSerif-Italic.ttf:libserif-italic.xml
LiberationSerif-BoldItalic.ttf:libserif-bolditalic.xml
LiberationSans-Regular.ttf:libsans.xml
LiberationSans-Bold.ttf:libsans-bold.xml
LiberationSans-Italic.ttf:libsans-italic.xml
LiberationSans-BoldItalic.ttf:libsans-bolditalic.xml"
	local lttf lout lsrc
	while IFS= read -r line; do
		[ -z "$line" ] && continue
		lttf="${line%%:*}"; lout="${line#*:}"; lsrc="$FOP_SRC/fonts/$lttf"
		[ -f "$lsrc" ] || { c_warn "[fop] gömülü font yok: $lsrc (atlandı)"; continue; }
		cp "$lsrc" "$fdir/$lttf"
		"$jr" -cp "$JAR" org.apache.fop.fonts.apps.TTFReader "$lsrc" "$fdir/$lout" >/dev/null 2>&1 \
			|| c_warn "[fop] Liberation metriği üretilemedi: $lout"
	done <<< "$libmap"
	c_ok "[fop] $(ls "$fdir"/Liberation*.ttf 2>/dev/null | wc -l | tr -d ' ') gömülü yedek font (Liberation) pakete eklendi."

	# 2) Runtime yardımcı sınıfları (macosfop.FopFonts + macosfop.ITextFonts) derle + jar'a enjekte et
	#    (FopFactory/BaseFont için derleme classpath'i = JAR)
	rm -rf "$BUILD/_fophelper"; mkdir -p "$BUILD/_fophelper"
	"$jc" --release 11 -cp "$JAR" -d "$BUILD/_fophelper" \
		"$FOP_SRC/macosfop/FopFonts.java" "$FOP_SRC/macosfop/ITextFonts.java" "$FOP_SRC/macosfop/PageFix.java" \
		|| { c_warn "[fop] yardımcı sınıflar derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_fophelper" && zip -q -r "$JAR" macosfop )

	# 3) Sürücüleri Javassist ile yamala: FOP (b/a) newInstance→FopFonts.apply ve
	#    iText FontMapper (b/c) awtToPdf→ITextFonts.map (yardımcılar 2. adımda eklendi)
	rm -rf "$BUILD/_foppatch"; mkdir -p "$BUILD/_foppatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_foppatch" "$FOP_SRC/FopConfigPatch.java" \
		|| { c_warn "[fop] FopConfigPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_foppatch:$jvs" FopConfigPatch "$JAR" "$BUILD/_foppatch/out" \
		|| die "[fop] b/a yamalanamadı (UDE sürümü değişmiş olabilir)."
	( cd "$BUILD/_foppatch/out" && zip -q -r "$JAR" tr )
	c_ok "[fop] PDF Türkçe harf yaması uygulandı (metrikler package'da pakete konur)."
}

apply_filedialog() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$FILEDIALOG" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla (çağrı yeniden yazımı tek seferlik)
	if unzip -l "$JAR" 2>/dev/null | grep 'macosfiledialog/MacFileDialog.class' >/dev/null 2>&1; then
		c_ok "[filedialog] zaten yamalı, atlandı."; return 0
	fi
	c_info "[filedialog] native macOS dosya pencereleri yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[filedialog] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[filedialog] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ikon/fop yamasıyla ortak)
	# 1) köprü sınıfını jar'a karşı derle + enjekte et (patcher'dan ÖNCE)
	rm -rf "$BUILD/_fdhelper"; mkdir -p "$BUILD/_fdhelper"
	"$jc" --release 11 -cp "$JAR" -d "$BUILD/_fdhelper" "$FD_SRC/macosfiledialog/MacFileDialog.java" \
		|| { c_warn "[filedialog] köprü sınıfı derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_fdhelper" && zip -q -r "$JAR" macosfiledialog )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_fdpatch"; mkdir -p "$BUILD/_fdpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_fdpatch" "$FD_SRC/FileDialogPatch.java" \
		|| { c_warn "[filedialog] FileDialogPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_fdpatch:$jvs" FileDialogPatch "$JAR" "$BUILD/_fdpatch/out" \
		|| die "[filedialog] çağrılar yamalanamadı (UDE sürümü değişmiş olabilir)."
	( cd "$BUILD/_fdpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[filedialog] native dosya pencereleri yaması uygulandı."
}

apply_caretfix() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$CARETFIX" = "1" ] || return 0
	c_info "[caret] metin imleci temiz 1px çizim yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[caret] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[caret] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ortak)
	rm -rf "$BUILD/_caretpatch"; mkdir -p "$BUILD/_caretpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_caretpatch" "$CARET_SRC/CaretPatch.java" \
		|| { c_warn "[caret] CaretPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_caretpatch:$jvs" CaretPatch "$JAR" "$BUILD/_caretpatch/out" \
		|| die "[caret] imleç yaması uygulanamadı (UDE sürümü değişmiş olabilir)."
	( cd "$BUILD/_caretpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[caret] temiz 1px imleç yaması uygulandı."
}

apply_bufread() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$BUFREAD" = "1" ] || return 0
	c_info "[bufread] belge bayt önbelleği tamponlu okuma yaması (büyük UDF açılış donması)…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[bufread] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[bufread] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ortak)
	rm -rf "$BUILD/_bufreadpatch"; mkdir -p "$BUILD/_bufreadpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_bufreadpatch" "$BUFREAD_SRC/BufReadPatch.java" \
		|| { c_warn "[bufread] BufReadPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_bufreadpatch:$jvs" BufReadPatch "$JAR" "$BUILD/_bufreadpatch/out" \
		|| die "[bufread] tamponlu okuma yaması uygulanamadı (UDE sürümü değişmiş olabilir)."
	if [ -d "$BUILD/_bufreadpatch/out/tr" ]; then
		( cd "$BUILD/_bufreadpatch/out" && zip -q -r "$JAR" tr )
		c_ok "[bufread] tamponlu okuma yaması uygulandı."
	else
		c_ok "[bufread] zaten yamalı, atlandı."
	fi
}

apply_pdffresh() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$PDFFRESH" = "1" ] || return 0
	c_info "[pdffresh] PDF dışa aktarımı taze serialize yaması ('önce Kaydet' gereksinimini kaldırır)…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[pdffresh] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[pdffresh] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ortak)
	rm -rf "$BUILD/_pdffreshpatch"; mkdir -p "$BUILD/_pdffreshpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_pdffreshpatch" "$PDFFRESH_SRC/PdfFreshPatch.java" \
		|| { c_warn "[pdffresh] PdfFreshPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_pdffreshpatch:$jvs" PdfFreshPatch "$JAR" "$BUILD/_pdffreshpatch/out" \
		|| die "[pdffresh] PDF taze serialize yaması uygulanamadı (UDE sürümü değişmiş olabilir)."
	if [ -d "$BUILD/_pdffreshpatch/out/tr" ]; then
		( cd "$BUILD/_pdffreshpatch/out" && zip -q -r "$JAR" tr )
		c_ok "[pdffresh] PDF taze serialize yaması uygulandı."
	else
		c_ok "[pdffresh] zaten yamalı, atlandı."
	fi
}

apply_linespacing() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$LINESPACING" = "1" ] || return 0
	c_info "[linespacing] satır aralığı menüsüne 1.5 ekleniyor (satıcı unutmuş)…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[linespacing] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[linespacing] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ortak)
	rm -rf "$BUILD/_lspatch"; mkdir -p "$BUILD/_lspatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_lspatch" "$LINESPACING_SRC/LineSpacingPatch.java" \
		|| { c_warn "[linespacing] LineSpacingPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_lspatch:$jvs" LineSpacingPatch "$JAR" "$BUILD/_lspatch/out" \
		|| die "[linespacing] 1.5 yaması uygulanamadı (UDE sürümü değişmiş olabilir)."
	if [ -d "$BUILD/_lspatch/out/tr" ]; then
		( cd "$BUILD/_lspatch/out" && zip -q -r "$JAR" tr )
		c_ok "[linespacing] satır aralığı menüsüne 1.5 eklendi."
	else
		c_ok "[linespacing] zaten yamalı, atlandı."
	fi
}

apply_imagefull() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$IMGFULL" = "1" ] || return 0
	c_info "[imagefull] satır-içi imaj tam-çözünürlük yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[imagefull] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[imagefull] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ikon/fop/filedialog yamasıyla ortak)
	rm -rf "$BUILD/_imgpatch"; mkdir -p "$BUILD/_imgpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_imgpatch" "$IMG_SRC/ImageInsertPatch.java" \
		|| { c_warn "[imagefull] ImageInsertPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_imgpatch:$jvs" ImageInsertPatch "$JAR" "$BUILD/_imgpatch/out" \
		|| die "[imagefull] çekirdek yama uygulanamadı (UDE sürümü değişmiş olabilir)."
	( cd "$BUILD/_imgpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[imagefull] tam-çözünürlük yaması uygulandı."
}

apply_imagefix() {  # $1=JAR — patch_jar içinden çağrılır (apply_imagefull'DAN SONRA)
	local JAR="$1"
	[ "$IMGFIX" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla (grep -q DEĞİL — SIGPIPE/pipefail tuzağı).
	if unzip -l "$JAR" 2>/dev/null | grep 'macosimgfix/ImageFit.class' >/dev/null 2>&1; then
		c_ok "[imagefix] zaten yamalı, atlandı."; return 0
	fi
	c_info "[imagefix] okunamayan görselde uyarı + eklenen görseli sayfaya sığdırma yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[imagefix] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[imagefix] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) helper'ları derle + jar'a enjekte et (patcher'dan ÖNCE; Javassist köprü
	#    ifadeleri macosimgfix.* sınıflarını jar classpath'inden çözer)
	rm -rf "$BUILD/_imgfixhelper"; mkdir -p "$BUILD/_imgfixhelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_imgfixhelper" \
		"$IMGFIX_SRC/macosimgfix/ImageFit.java" "$IMGFIX_SRC/macosimgfix/ImageLoad.java" \
		|| { c_warn "[imagefix] helper'lar derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_imgfixhelper" && zip -q -r "$JAR" macosimgfix )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_imgfixpatch"; mkdir -p "$BUILD/_imgfixpatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_imgfixpatch" "$IMGFIX_SRC/ImageFixPatch.java" \
		|| { c_warn "[imagefix] ImageFixPatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_imgfixpatch:$jvs" ImageFixPatch "$JAR" "$BUILD/_imgfixpatch/out"; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macosimgfix/*' >/dev/null 2>&1 || true
		c_warn "[imagefix] yama uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_imgfixpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[imagefix] görsel ekleme yaması uygulandı."
}

apply_bgimage() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$BGIMG" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla (grep -q DEĞİL — SIGPIPE/pipefail tuzağı).
	if unzip -l "$JAR" 2>/dev/null | grep 'macosbgimage/BgPaint.class' >/dev/null 2>&1; then
		c_ok "[bgimage] zaten yamalı, atlandı."; return 0
	fi
	c_info "[bgimage] sayfa arka plan resmi (antet) önbellekli çizim yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[bgimage] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[bgimage] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) helper'ı derle + jar'a enjekte et (patcher'dan ÖNCE; Javassist köprü ifadesi
	#    macosbgimage.BgPaint'i jar classpath'inden çözer)
	rm -rf "$BUILD/_bgimghelper"; mkdir -p "$BUILD/_bgimghelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_bgimghelper" \
		"$BGIMG_SRC/macosbgimage/BgPaint.java" \
		|| { c_warn "[bgimage] helper derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_bgimghelper" && zip -q -r "$JAR" macosbgimage )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_bgimgpatch"; mkdir -p "$BUILD/_bgimgpatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_bgimgpatch" "$BGIMG_SRC/BgImagePatch.java" \
		|| { zip -q -d "$JAR" 'macosbgimage/*' >/dev/null 2>&1 || true
		     c_warn "[bgimage] BgImagePatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_bgimgpatch:$jvs" BgImagePatch "$JAR" "$BUILD/_bgimgpatch/out" \
		|| [ ! -d "$BUILD/_bgimgpatch/out/tr" ]; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macosbgimage/*' >/dev/null 2>&1 || true
		c_warn "[bgimage] yama uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_bgimgpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[bgimage] arka plan resmi önbellekli çizim yaması uygulandı."
}

apply_pasteimage() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$PASTEIMG" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla (cast yeniden yazımı tek seferlik).
	# grep -q DEĞİL (SIGPIPE/pipefail tuzağı): grep tüm girdiyi okuyup >/dev/null'a yazar.
	if unzip -l "$JAR" 2>/dev/null | grep 'macospasteimage/Conv.class' >/dev/null 2>&1; then
		c_ok "[pasteimage] zaten yamalı, atlandı."; return 0
	fi
	c_info "[pasteimage] panodan imaj yapıştırma (macOS Retina cast) yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[pasteimage] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[pasteimage] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) dönüştürücü helper'ı derle + jar'a enjekte et (patcher'dan ÖNCE; replace derlemesi
	#    Conv'u jar classpath'inden çözer)
	rm -rf "$BUILD/_pastehelper"; mkdir -p "$BUILD/_pastehelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_pastehelper" "$PASTE_SRC/macospasteimage/Conv.java" \
		|| { c_warn "[pasteimage] Conv derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_pastehelper" && zip -q -r "$JAR" macospasteimage )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_pastepatch"; mkdir -p "$BUILD/_pastepatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_pastepatch" "$PASTE_SRC/PasteImagePatch.java" \
		|| { c_warn "[pasteimage] PasteImagePatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_pastepatch:$jvs" PasteImagePatch "$JAR" "$BUILD/_pastepatch/out"; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macospasteimage/*' >/dev/null 2>&1 || true
		c_warn "[pasteimage] cast yaması uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_pastepatch/out" && zip -q -r "$JAR" tr )
	c_ok "[pasteimage] panodan imaj yapıştırma yaması uygulandı."
}

apply_pasterich() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$PASTERICH" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla (grep -q DEĞİL — SIGPIPE/pipefail tuzağı).
	if unzip -l "$JAR" 2>/dev/null | grep 'macospasterich/RichPaste.class' >/dev/null 2>&1; then
		c_ok "[pasterich] zaten yamalı, atlandı."; return 0
	fi
	c_info "[pasterich] harici stilli yapıştırma yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[pasterich] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[pasterich] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) Saf-Java HTML→content.xml dönüştürücü sınıflarını derle + jar'a enjekte et
	#    (patcher'dan ÖNCE; insertBefore derlemesi RichPaste.docOf/fromClipboardHtml'i
	#    jar classpath'inden çözer). Tüm macospasterich/*.java derlenir — harici bağımlılık yok.
	rm -rf "$BUILD/_prhelper"; mkdir -p "$BUILD/_prhelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_prhelper" \
		"$PASTERICH_SRC"/macospasterich/*.java \
		|| { c_warn "[pasterich] dönüştürücü derlenemedi; yama atlandı."; return 0; }
	# 1b) pbrich Swift yardımcısı: panoyu Cocoa ile okuyup imaj-GÖMÜLÜ HTML üretir
	#     (Pages/TextEdit/Mail panoya yalnız RTF/RTFD koyar; textutil imajı dosya
	#     referansı verir, bu ikili base64 data-uri gömer). Jar'a kaynak olarak konur,
	#     RichPaste çalışma-anında çıkarıp çağırır. swiftc yoksa atlanır (textutil yedeği).
	if command -v swiftc >/dev/null 2>&1; then
		if swiftc -O "$PASTERICH_SRC/pbrich.swift" -o "$BUILD/_prhelper/macospasterich/pbrich" 2>/dev/null; then
			c_ok "[pasterich] pbrich (pano→imaj-gömülü HTML) derlendi."
		else
			c_warn "[pasterich] pbrich derlenemedi; Pages imajı devre dışı (textutil yedeği metin/tablo verir)."
		fi
	else
		c_warn "[pasterich] swiftc yok; Pages imajı devre dışı (textutil yedeği metin/tablo verir)."
	fi
	( cd "$BUILD/_prhelper" && zip -q -r "$JAR" macospasterich )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_prpatch"; mkdir -p "$BUILD/_prpatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_prpatch" "$PASTERICH_SRC/PasteRichPatch.java" \
		|| { c_warn "[pasterich] PasteRichPatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_prpatch:$jvs" PasteRichPatch "$JAR" "$BUILD/_prpatch/out"; then
		zip -q -d "$JAR" 'macospasterich/*' >/dev/null 2>&1 || true
		c_warn "[pasterich] kanca uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_prpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[pasterich] harici stilli yapıştırma yaması uygulandı."
}

apply_plainpaste() {  # $1=JAR — patch_jar içinden çağrılır (apply_pasterich'TEN SONRA)
	local JAR="$1"
	[ "$PLAINPASTE" = "1" ] || return 0
	# PlainPaste sınıfı pasterich tarafından enjekte edilir; PASTERICH kapalıysa yok.
	if ! unzip -l "$JAR" 2>/dev/null | grep 'macospasterich/PlainPaste.class' >/dev/null 2>&1; then
		c_warn "[plainpaste] macospasterich/PlainPaste yok (PASTERICH kapalı?); yama atlandı."; return 0
	fi
	# İdempotans: EditContextMenuWidget$1 zaten yamalıysa patcher kendisi atlar
	# (boş çıktı üretir); aşağıda org/ dizini kontrol edilir.
	c_info "[plainpaste] sağ tık Formatsız Yapıştır yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[plainpaste] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[plainpaste] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist
	rm -rf "$BUILD/_pppatch"; mkdir -p "$BUILD/_pppatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_pppatch" "$PASTERICH_SRC/PlainPastePatch.java" \
		|| { c_warn "[plainpaste] PlainPastePatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_pppatch:$jvs" PlainPastePatch "$JAR" "$BUILD/_pppatch/out"; then
		c_warn "[plainpaste] kanca uygulanamadı (lafwidget sürümü değişmiş olabilir); atlandı."
		return 0
	fi
	# Patcher boş çıktı üretebilir (zaten yamalı dalı) → tr/ yoksa zip'e dokunma.
	if [ -d "$BUILD/_pppatch/out/tr" ]; then
		( cd "$BUILD/_pppatch/out" && zip -q -r "$JAR" tr )
		c_ok "[plainpaste] sağ tık Formatsız Yapıştır yaması uygulandı."
	else
		c_ok "[plainpaste] zaten yamalı, atlandı."
	fi
}

apply_imgresize() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$IMGRESIZE" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla.
	# grep -q DEĞİL (SIGPIPE/pipefail tuzağı): grep tüm girdiyi okuyup >/dev/null'a yazar.
	if unzip -l "$JAR" 2>/dev/null | grep 'macosimgresize/ImageResizeController.class' >/dev/null 2>&1; then
		c_ok "[imgresize] zaten yamalı, atlandı."; return 0
	fi
	c_info "[imgresize] fare ile imaj boyutlandırma yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[imgresize] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[imgresize] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) denetçi helper'ı derle + jar'a enjekte et (patcher'dan ÖNCE; intercept
	#    çağrısı derlemesi denetçiyi jar classpath'inden çözer)
	rm -rf "$BUILD/_resizehelper"; mkdir -p "$BUILD/_resizehelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_resizehelper" "$RESIZE_SRC/macosimgresize/ImageResizeController.java" \
		|| { c_warn "[imgresize] ImageResizeController derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_resizehelper" && zip -q -r "$JAR" macosimgresize )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_resizepatch"; mkdir -p "$BUILD/_resizepatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_resizepatch" "$RESIZE_SRC/ImageResizePatch.java" \
		|| { c_warn "[imgresize] ImageResizePatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_resizepatch:$jvs" ImageResizePatch "$JAR" "$BUILD/_resizepatch/out"; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macosimgresize/*' >/dev/null 2>&1 || true
		c_warn "[imgresize] hj yaması uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_resizepatch/out" && zip -q -r "$JAR" tr )
	c_ok "[imgresize] fare ile imaj boyutlandırma yaması uygulandı."
}

apply_livetoggle() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$LIVETOGGLE" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla.
	# grep -q DEĞİL (SIGPIPE/pipefail tuzağı): grep tüm girdiyi okuyup >/dev/null'a yazar.
	if unzip -l "$JAR" 2>/dev/null | grep 'macoslivetoggle/LiveToggle.class' >/dev/null 2>&1; then
		c_ok "[livetoggle] zaten yamalı, atlandı."; return 0
	fi
	c_info "[livetoggle] otomatik düzeltme seçenekleri anında-etkin yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[livetoggle] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[livetoggle] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) helper'ı derle + jar'a enjekte et (patcher'dan ÖNCE; insertBefore/After
	#    derlemesi LiveToggle'ı jar classpath'inden çözer)
	rm -rf "$BUILD/_ltghelper"; mkdir -p "$BUILD/_ltghelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_ltghelper" "$LIVETOGGLE_SRC/macoslivetoggle/LiveToggle.java" \
		|| { c_warn "[livetoggle] LiveToggle derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_ltghelper" && zip -q -r "$JAR" macoslivetoggle )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_ltgpatch"; mkdir -p "$BUILD/_ltgpatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_ltgpatch" "$LIVETOGGLE_SRC/LiveTogglePatch.java" \
		|| { c_warn "[livetoggle] LiveTogglePatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_ltgpatch:$jvs" LiveTogglePatch "$JAR" "$BUILD/_ltgpatch/out"; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macoslivetoggle/*' >/dev/null 2>&1 || true
		c_warn "[livetoggle] toggle yaması uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_ltgpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[livetoggle] seçenekler artık anında etkin (restart gerekmez)."
}

apply_antet() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$ANTET" = "1" ] || return 0
	# İdempotans: helper zaten enjekte edilmişse atla.
	# grep -q DEĞİL (SIGPIPE/pipefail tuzağı): grep tüm girdiyi okuyup >/dev/null'a yazar.
	if unzip -l "$JAR" 2>/dev/null | grep 'macosantet/AntetUI.class' >/dev/null 2>&1; then
		c_ok "[antet] zaten yamalı, atlandı."; return 0
	fi
	c_info "[antet] Antetlerim bölümü yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[antet] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[antet] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) helper'ları derle + jar'a enjekte et (patcher'dan ÖNCE; insertAfter
	#    derlemesi AntetUI'yi jar classpath'inden çözer)
	rm -rf "$BUILD/_antethelper"; mkdir -p "$BUILD/_antethelper"
	"$jc" --release 11 -encoding UTF-8 -d "$BUILD/_antethelper" \
		"$ANTET_SRC/macosantet/AntetLog.java" \
		"$ANTET_SRC/macosantet/AntetStore.java" \
		"$ANTET_SRC/macosantet/AntetUI.java" \
		|| { c_warn "[antet] helper derlenemedi; yama atlandı."; return 0; }
	( cd "$BUILD/_antethelper" && zip -q -r "$JAR" macosantet )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_antetpatch"; mkdir -p "$BUILD/_antetpatch/out"
	"$jc" --release 11 -encoding UTF-8 -cp "$jvs" -d "$BUILD/_antetpatch" "$ANTET_SRC/AntetPatch.java" \
		|| { c_warn "[antet] AntetPatch derlenemedi; yama atlandı."; return 0; }
	if ! "$jr" -cp "$BUILD/_antetpatch:$jvs" AntetPatch "$JAR" "$BUILD/_antetpatch/out"; then
		# Yarım-yama bırakma: helper'ı geri çıkar ki idempotans kontrolü yanılmasın.
		zip -q -d "$JAR" 'macosantet/*' >/dev/null 2>&1 || true
		c_warn "[antet] diyalog yaması uygulanamadı (UDE sürümü değişmiş olabilir); yama geri alındı."
		return 0
	fi
	( cd "$BUILD/_antetpatch/out" && zip -q -r "$JAR" tr )
	c_ok "[antet] Antetlerim bölümü eklendi (kişisel antetler + sayfaya sığdırma)."
}

apply_skin() {  # $1=JAR — patch_jar içinden çağrılır
	local JAR="$1"
	[ "$SKIN" = "1" ] || return 0
	if unzip -l "$JAR" 2>/dev/null | grep 'macosskin/.skin-patched' >/dev/null 2>&1; then
		c_ok "[skin] zaten yamalı, atlandı."; return 0
	fi
	c_info "[skin] modern düz skin + Flamingo şerit yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[skin] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[skin] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (diğer yamalarla ortak)
	# 1) FlatUdeSkin'i jar'a karşı derle + enjekte et (patcher'dan ÖNCE)
	rm -rf "$BUILD/_skinhelper"; mkdir -p "$BUILD/_skinhelper"
	"$jc" --release 11 -cp "$JAR" -d "$BUILD/_skinhelper" \
		"$SKIN_SRC/macosskin/DarkMode.java" "$SKIN_SRC/macosskin/IconDarken.java" \
		"$SKIN_SRC/macosskin/ModeAwareImage.java" \
		"$SKIN_SRC/macosskin/ModeSwitch.java" \
		"$SKIN_SRC/macosskin/FlatUdeSkin.java" "$SKIN_SRC/macosskin/FlatUdeDarkSkin.java" \
		"$SKIN_SRC/macosskin/FlatFontPolicy.java" \
		"$SKIN_SRC/macosskin/WordTooltip.java" \
		"$SKIN_SRC/macosskin/WordCombo.java" \
		"$SKIN_SRC/macosskin/PopupRemap.java" \
		"$SKIN_SRC/macosskin/MenuMarks.java" \
		"$SKIN_SRC/macosskin/WordCheck.java" \
		"$SKIN_SRC/macosskin/WordButton.java" \
		"$SKIN_SRC/macosskin/WordTabs.java" \
		"$SKIN_SRC/macosskin/WordField.java" \
		"$SKIN_SRC/macosskin/FlatEtchedBorder.java" \
		"$SKIN_SRC/macosskin/DarkPage.java" \
		|| { c_warn "[skin] skin helper'ları derlenemedi; yama atlandı."; return 0; }
	# colorschemes resource'larını helper ağacına kopyala
	if [ -f "$SKIN_SRC/macosskin/flatude.colorschemes" ]; then
		cp "$SKIN_SRC/macosskin/flatude.colorschemes" "$BUILD/_skinhelper/macosskin/"
	fi
	if [ -f "$SKIN_SRC/macosskin/flatude-dark.colorschemes" ]; then
		cp "$SKIN_SRC/macosskin/flatude-dark.colorschemes" "$BUILD/_skinhelper/macosskin/"
	fi
	( cd "$BUILD/_skinhelper" && zip -q -r "$JAR" macosskin )
	# 2) patcher'ı derle + çalıştır + çıktıyı jar'a enjekte et
	rm -rf "$BUILD/_skinpatch"; mkdir -p "$BUILD/_skinpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_skinpatch" "$SKIN_SRC/SkinPatch.java" \
		|| { c_warn "[skin] SkinPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_skinpatch:$jvs" SkinPatch "$JAR" "$BUILD/_skinpatch/out" \
		|| die "[skin] çekirdek yama uygulanamadı (UDE/Substance sürümü değişmiş olabilir)."
	( cd "$BUILD/_skinpatch/out" && zip -q -r "$JAR" . -x '.*' )
	# başarı işareti: idempotans guard'ı yalnız patcher başarılıysa tetiklenir
	( cd "$BUILD/_skinpatch/out" && mkdir -p macosskin && : > macosskin/.skin-patched && zip -q "$JAR" macosskin/.skin-patched )
	c_ok "[skin] FlatUdeSkin kuruldu (düz painter)."
}

apply_zemberek() {  # $1=JAR — patch_jar içinden çağrılır (PLAINPASTE'ten SONRA; ikisi de text.fK yazar)
	local JAR="$1"
	[ "$ZEMBEREKLAZY" = "1" ] || return 0
	c_info "[zemberek] yazım denetimi kapalıyken açılışta sözlük yüklememe yaması…"
	local jr jc jvs
	jr="$(java17)"  || { c_warn "[zemberek] 17+ java yok, yama atlandı."; return 0; }
	jc="$(javac17)" || { c_warn "[zemberek] 17+ javac yok, yama atlandı."; return 0; }
	jvs="$(icon_deps)"   # Javassist (ortak)
	rm -rf "$BUILD/_zemberekpatch"; mkdir -p "$BUILD/_zemberekpatch/out"
	"$jc" --release 11 -cp "$jvs" -d "$BUILD/_zemberekpatch" "$ZEMBEREK_SRC/ZemberekLazyPatch.java" \
		|| { c_warn "[zemberek] ZemberekLazyPatch derlenemedi; yama atlandı."; return 0; }
	"$jr" -cp "$BUILD/_zemberekpatch:$jvs" ZemberekLazyPatch "$JAR" "$BUILD/_zemberekpatch/out" \
		|| die "[zemberek] Zemberek tembel yükleme yaması uygulanamadı (UDE sürümü değişmiş olabilir)."
	# fk.class/fK.class harf-duyarsız FS'te çakışır → patcher ayrı alt ağaçlara yazar
	local d n=0
	for d in "$BUILD/_zemberekpatch/out"/*/; do
		[ -d "$d/tr" ] || continue
		( cd "$d" && zip -q -r "$JAR" tr ); n=$((n+1))
	done
	if [ "$n" -gt 0 ]; then
		c_ok "[zemberek] Zemberek tembel yükleme yaması uygulandı ($n sınıf)."
	else
		c_ok "[zemberek] zaten yamalı, atlandı."
	fi
}

patch_jar() {
	local JAR="$SRC_APP_DIR/app/Contents/Java/editor-app.jar"
	[ -s "$JAR" ] || die "Önce 'download' çalıştır."
	[ -s "$SQLITE_JAR" ] || die "Önce 'deps' çalıştır."
	c_info "editor-app.jar yamalama (sqlite swap + gömülü eawt çıkar)…"
	# sqlite 3.7.2 -> 3.46
	zip -q -d "$JAR" 'org/sqlite/*' 'native/*' 'META-INF/maven/org.xerial/*' >/dev/null 2>&1 || true
	local stage; stage="$(mktemp -d)"
	( cd "$stage" && unzip -qo "$SQLITE_JAR" -x 'META-INF/MANIFEST.MF' )
	( cd "$stage" && zip -q -r -X "$JAR" org META-INF sqlite-jdbc.properties )
	rm -rf "$stage"
	# Gömülü (Java 8 native-bağımlı) com.apple.eawt/eio sınıflarını çıkar (shim sağlayacak)
	zip -q -d "$JAR" 'com/apple/eawt/*' 'com/apple/eio/*' >/dev/null 2>&1 || true
	apply_icons "$JAR"
	apply_fop_fonts "$JAR"
	apply_filedialog "$JAR"
	apply_caretfix "$JAR"
	apply_pdffresh "$JAR"
	apply_bufread "$JAR"
	apply_linespacing "$JAR"
	apply_imagefull "$JAR"
	apply_imagefix "$JAR"
	apply_pasteimage "$JAR"
	apply_bgimage "$JAR"
	apply_pasterich "$JAR"
	apply_plainpaste "$JAR"
	apply_zemberek "$JAR"
	apply_imgresize "$JAR"
	apply_livetoggle "$JAR"
	apply_antet "$JAR"
	apply_skin "$JAR"
	unzip -l "$JAR" | grep "Mac/$SQLITE_ARCH/libsqlitejdbc.dylib" >/dev/null || die "sqlite swap başarısız!"
	unzip -p "$JAR" META-INF/MANIFEST.MF | grep 'WPAppManager' >/dev/null || die "Main-Class kayboldu!"
	c_ok "jar yamalandı (sqlite 3.46 + eawt çıkarıldı)"
}

package() {
	[ -d "$SRC_APP_DIR/app" ] || die "Önce 'download' çalıştır."
	[ -d "$BUILD/_shim" ] || die "Önce 'shim' çalıştır."
	[ -d "$BUILD/_textkeys" ] || die "Önce 'textkeys' çalıştır."
	[ -d "$BUILD/_zoom" ] || die "Önce 'zoom' çalıştır."
	local jp; jp="$(find_jpackage)" || die "jpackage yok → scripts/build.sh jpackage-jdk"
	local rt; rt="$(jdk11_home)"
	[ -n "$rt" ] || { jdk11_rejected; die "Gömülmeye uygun Java 11 yok → scripts/build.sh jdk"; }
	[ -f "$rt/lib/jli/libjli.dylib" ] || die "Java 11 runtime layout farklı: $rt"
	c_info "Gömülecek runtime: $rt"
	c_info "  sağlayıcı: $(jvm_desc "$rt")"

	# Shenandoah GC bazı Zulu 11 alt-derlemelerinde (Azul'un "en güncel" API'si zamanla
	# farklı bir build döndürebiliyor) yok; varsa hızlı/düşük-duraklamalı GC olarak
	# etkinleştir, yoksa JVM "Unrecognized VM option" ile açılışta çökeceğine varsayılan
	# GC'ye (G1) sessizce düş. Gömülecek runtime'ın kendisiyle test edilir.
	local shen_opts=()
	if "$rt/bin/java" -XX:+UnlockExperimentalVMOptions -XX:+UseShenandoahGC -version >/dev/null 2>&1; then
		shen_opts=(--java-options -XX:+UnlockExperimentalVMOptions \
			--java-options -XX:+UseShenandoahGC \
			--java-options -XX:ShenandoahUncommitDelay=10000 \
			--java-options -XX:ShenandoahGuaranteedGCInterval=120000)
		c_ok "Shenandoah GC destekleniyor, etkinleştirildi."
	else
		c_warn "Bu Java 11 runtime'ı ($(jvm_desc "$rt")) Shenandoah GC desteklemiyor; varsayılan GC (G1) kullanılacak."
	fi

	c_info "jpackage girdisi hazırlanıyor…"
	local JAVA="$SRC_APP_DIR/app/Contents/Java"
	local in="$BUILD/_input"; rm -rf "$in"; mkdir -p "$in"
	cp "$JAVA/editor-app.jar" "$in/"
	# PDF Türkçe harf yaması: FOP metrik XML'leri Contents/app/fopfonts'a (jar yanına) →
	# çalışma zamanında FopFonts bunları CodeSource'tan bulup setUserConfig'e verir.
	[ -d "$BUILD/_fopfonts" ] && { mkdir -p "$in/fopfonts"; cp "$BUILD/_fopfonts/"* "$in/fopfonts/" 2>/dev/null || true; }
	cp "$JAVA/"*.gif "$in/" 2>/dev/null || true
	cp "$JAVA/"*.ico "$in/" 2>/dev/null || true
	cp "$JAVA/BENIOKU.txt" "$in/" 2>/dev/null || true
	# eawt-shim'i jar yapıp girdiye koy (--patch-module ile yüklenecek)
	( cd "$BUILD/_shim" && "$(dirname "$jp")/jar" cf "$in/eawt-shim.jar" com )
	# macOS metin kısayolları agent'ını jar yap (-javaagent ile yüklenecek)
	printf 'Premain-Class: macostextkeys.MacTextKeys\nAgent-Class: macostextkeys.MacTextKeys\n' > "$BUILD/_textkeys/MANIFEST.MF"
	( cd "$BUILD/_textkeys" && "$(dirname "$jp")/jar" cfm "$in/macos-textkeys.jar" MANIFEST.MF macostextkeys )
	# Native diyalog kısayolları dylib'i agent jar'ın yanına ($APPDIR) — agent System.load eder.
	cp "$BUILD/_textkeys/libnativedialogkeys.dylib" "$in/" || die "libnativedialogkeys.dylib eksik (textkeys yeniden çalıştır)."
	printf 'Premain-Class: macoszoom.MacZoom\nAgent-Class: macoszoom.MacZoom\n' > "$BUILD/_zoom/MANIFEST.MF"
	( cd "$BUILD/_zoom" && "$(dirname "$jp")/jar" cfm "$in/macos-zoom.jar" MANIFEST.MF macoszoom )
	# SKIN=1 görünüm agent'ı (bütünleşik başlık + WebMemoryBar); SKIN=0'da jar üretilmez,
	# -javaagent satırı da eklenmez (eksik jar'da JVM hiç başlamaz).
	local lookopts=()
	if [ -d "$BUILD/_lookagent/macoslook" ]; then
		printf 'Premain-Class: macoslook.MacLook\nAgent-Class: macoslook.MacLook\n' > "$BUILD/_lookagent/MANIFEST.MF"
		( cd "$BUILD/_lookagent" && "$(dirname "$jp")/jar" cfm "$in/macos-look.jar" MANIFEST.MF macoslook )
		lookopts=(--java-options '-javaagent:$APPDIR/macos-look.jar' \
			--java-options '-Dapple.awt.application.appearance=system')
	fi
	# TEXTREPLACE=0: macOS Metin Değiştirme genişleticisi kapalı (agent kuruluma hiç girmez).
	local tropts=()
	[ "$TEXTREPLACE" = "1" ] || tropts=(--java-options '-Dmacostextreplace.off=1')
	local icns; icns="$(ls "$SRC_APP_DIR/app/Contents/Resources/"*.icns 2>/dev/null | head -1)"
	local ude_ver; ude_ver="$(plutil -extract CFBundleVersion raw "$SRC_APP_DIR/app/Contents/Info.plist" 2>/dev/null || echo 1.0)"
	local assoc="$BUILD/_udf.properties"
	printf 'extension=udf\nmime-type=application/x-uyap-udf\ndescription=Uyap Doküman\n' > "$assoc"

	c_info "jpackage ile .app paketleniyor (Java 11 + eawt-shim, v$ude_ver)…"
	rm -rf "$APP" "$BUILD/$ASCII_NAME.app"
	"$jp" --type app-image --name "$ASCII_NAME" --app-version "$ude_ver" \
		--input "$in" --main-jar editor-app.jar --main-class "$MAIN_CLASS" \
		--arguments getNewWPInstance --arguments EDITOR_TYPE_DOCUMENT \
		--runtime-image "$rt" \
		--java-options '--patch-module=java.desktop=$APPDIR/eawt-shim.jar' \
		--java-options '--add-exports=java.desktop/com.apple.eawt=ALL-UNNAMED' \
		--java-options '--add-exports=java.desktop/com.apple.eio=ALL-UNNAMED' \
		--java-options '--add-opens=java.desktop/com.apple.eawt=ALL-UNNAMED' \
		--java-options '-javaagent:$APPDIR/macos-textkeys.jar' \
		--java-options '-javaagent:$APPDIR/macos-zoom.jar' \
		${lookopts[@]+"${lookopts[@]}"} \
		${tropts[@]+"${tropts[@]}"} \
		--java-options '-Dsun.security.smartcardio.library=/System/Library/Frameworks/PCSC.framework/Versions/A/PCSC' \
		--java-options -Xms128M --java-options -Xmx4096M \
		${shen_opts[@]+"${shen_opts[@]}"} \
		--java-options '-splash:$APPDIR/dokuman_editor_splash_screen_animated.gif' \
		${icns:+--icon "$icns"} \
		--mac-package-identifier "$BUNDLE_ID" --file-associations "$assoc" \
		--dest "$BUILD" 2>&1 | grep -viE 'NoSuchElement|No value' || true
	rm -f "$assoc"
	[ -d "$BUILD/$ASCII_NAME.app" ] || die "jpackage .app üretemedi."

	local plist="$BUILD/$ASCII_NAME.app/Contents/Info.plist"
	plutil -replace CFBundleName -string "$APP_NAME" "$plist"
	plutil -replace CFBundleDisplayName -string "$APP_NAME" "$plist" 2>/dev/null \
		|| plutil -insert CFBundleDisplayName -string "$APP_NAME" "$plist"
	plutil -replace NSHighResolutionCapable -bool true "$plist"
	# E-imza: PCSC kütüphane yolu jpackage launcher'a .cfg java-options ile geçmiyor;
	# JVM'in her zaman okuduğu JAVA_TOOL_OPTIONS'ı Launch Services (LSEnvironment) ile ver →
	# çift-tıkla açılışta -D garanti uygulanır (yol Versions/A; Current symlink kullanılmaz).
	plutil -insert LSEnvironment -json \
		'{"JAVA_TOOL_OPTIONS":"-Dsun.security.smartcardio.library=/System/Library/Frameworks/PCSC.framework/Versions/A/PCSC"}' \
		"$plist" 2>/dev/null || c_warn "LSEnvironment eklenemedi (plutil -json desteklemiyor?)"
	mv "$BUILD/$ASCII_NAME.app" "$APP"
	c_ok "Paketlendi: $APP ($(du -sh "$APP" | cut -f1))"
}

sign() {
	[ -d "$APP" ] || die "Önce 'package' çalıştır."
	c_info "ad-hoc imzalanıyor…"
	find "$APP" -name '._*' -delete 2>/dev/null || true
	codesign --force -s - --identifier "$BUNDLE_ID" "$APP"
	codesign --verify --strict "$APP" 2>/dev/null && c_ok "İmza geçerli (adhoc, strict)" || die "İmza doğrulanamadı."
}

# Sürükle-bırak yerleşimli .dmg üret (arka plan: assets/dmg-background.tiff).
# İkon konumları arka plandaki boş yuvalarla eşleşir: uygulama (170,220), Applications (490,220).
# DMG_OUT ile çıktı yolu özelleştirilebilir (CI sürüm etiketli ad verir).
dmg() {
	[ -d "$APP" ] || die "Önce 'package' (+ 'sign') çalıştır."
	command -v create-dmg >/dev/null || die "create-dmg yok → brew install create-dmg"
	local bg="$ROOT/assets/dmg-background.tiff"
	[ -f "$bg" ] || die "DMG arka planı yok: $bg (assets/dmg-background.svg'den üret)"
	local out="${DMG_OUT:-$BUILD/$ASCII_NAME-$JH_ARCH.dmg}"
	rm -f "$out"
	c_info "DMG üretiliyor (sürükle-bırak yerleşimi)…"
	create-dmg \
		--volname "$APP_NAME" \
		--background "$bg" \
		--window-pos 200 120 \
		--window-size 660 440 \
		--icon-size 120 \
		--icon "$APP_NAME.app" 170 220 \
		--app-drop-link 490 220 \
		--hide-extension "$APP_NAME.app" \
		--no-internet-enable \
		"$out" "$APP" \
		|| die "create-dmg başarısız."
	[ -f "$out" ] || die "DMG üretilemedi."
	c_ok "DMG: $out ($(du -sh "$out" | cut -f1))"
}

all() {
	check_deps || die "Ön koşul eksik (jdk / jpackage-jdk)."
	download; deps; shim; textkeys; zoom; lookagent; patch_jar; package; sign
	echo
	c_ok "BİTTİ → $APP"
	c_info "Çalıştır: open \"$APP\"   |   Kur: /Applications'a sürükle (çift-tık ile .udf açılır, Retina'da keskin)"
	c_warn "E-imza ancak gerçek kart + $JH_ARCH PKCS#11 middleware ile test edilebilir."
}

clean()     { c_info "build/ temizleniyor…"; rm -rf "$BUILD"; c_ok "temiz"; }
distclean() { c_info "build/ + downloads/ + vendor jar temizleniyor…"; rm -rf "$BUILD" "$DOWNLOADS" "$SQLITE_JAR"; c_ok "temiz"; }

help() {
	cat <<EOF
build.sh — UDE native $JH_ARCH .app üretici (Java 11 gömülü + eawt-shim)

Hedefler:
  all          Tüm hattı çalıştır (varsayılan)
  check-deps   Araç + $JH_ARCH Java 11 + jpackage denetimi
  jdk          Gömülecek $JH_ARCH Java 11 yoksa Azul Zulu 11 kur
  jpackage-jdk jpackage'lı 17+ JDK yoksa Azul Zulu 21 kur
  download     Paketi indir + kaynağı aç
  deps         sqlite-jdbc indir + $JH_ARCH dylib doğrula
  shim         eawt-shim derle
  textkeys     macOS metin kısayolları javaagent'ını derle (Option+Delete vb.)
  zoom         macOS trackpad zoom javaagent'ını derle (Cmd+iki parmak)
  patch        editor-app.jar yamala (sqlite swap + eawt çıkar + native dosya pencereleri)
  package      jpackage ile .app üret (Java 11 + shim, .udf ilişkilendirmeli)
  sign         ad-hoc codesign
  dmg          sürükle-bırak yerleşimli .dmg üret (create-dmg; DMG_OUT ile ad)
  clean / distclean

Ortam: UDE_ALLOW_ANY_JDK (1=makinedeki her Java 11 kabul edilir; varsayılan 0 →
                 yalnız OpenJDK derlemeleri gömülür, Oracle JDK 11 ile üretilen
                 .app açılışta SIGSEGV ile çöküyor)
       UDE_URL (boşsa indirme sayfasından güncel MAC paketi otomatik çözülür)
       UDE_DOWNLOAD_PAGE / UDE_ZIP (kaynak), SQLITE_VER (vars: $SQLITE_VER)
       ICONS (1=açık varsayılan | 0=kapalı; modern ikon override + HiDPI yükleyici yaması)
       FOPFONTS (1=açık varsayılan | 0=kapalı; PDF dışa aktarımda Türkçe harf
                 düzeltmesi — FOP'a gömülü macOS Arial/Times fontları tanıtılır)
       PASTEIMG (1=açık varsayılan | 0=kapalı; panodan imaj yapıştırma — macOS'ta
                 pano imajının Retina tipi BufferedImage cast'ini kırıyordu)
       IMGRESIZE (1=açık varsayılan | 0=kapalı; satır-içi imajı köşe
                 tutamaçlarıyla fare ile boyutlandırma — Word benzeri)
       IMGFIX (1=açık varsayılan | 0=kapalı; okunamayan görselde — HEIC/WEBP,
                 bozuk dosya — sessiz başarısızlık yerine Türkçe uyarı, ayrıca
                 eklenen görselin görünen boyutu sayfaya sığdırılır)
       BGIMG (1=açık varsayılan | 0=kapalı; sayfa arka plan resmi/antet bir kez
                 ölçeklenip önbellekten çizilir — antetli belgede yazma ve
                 kaydırma takılmaz)
       SKIN (1=açık varsayılan | 0=kapalı; modern düz Substance skin + Flamingo
                 şerit + font + nötr kanvas; macOS koyu görünümde koyu tema)
       LIVETOGGLE (1=açık varsayılan | 0=kapalı; Otomatik Büyük Harf / Baş
                 Harfler Büyük / Kelime Denetimi toggle'ları restart'sız anında
                 etkinleşir, "yeniden başlat" diyaloğu kalkar)
       ANTET (1=açık varsayılan | 0=kapalı; Arka Plan diyaloğunda Antetlerim
                 bölümü: kişisel antetler tek tıkla + sayfaya sığdırma)
EOF
}

# Kütüphane modu: tests/jdk-select-test.sh build.sh'ı source edip yalnız
# fonksiyonları kullanır; hedef çalıştırılmamalı.
if [ "${UDE_BUILD_LIB:-0}" = "1" ]; then return 0; fi

case "${1:-all}" in
	all) all ;; check-deps) check_deps ;; jdk) jdk ;; jpackage-jdk) jpackage_jdk ;;
	download) download ;; deps) deps ;; icon-deps) icon_deps ;; shim) shim ;; textkeys) textkeys ;; zoom) zoom ;; lookagent) lookagent ;; patch) patch_jar ;;
	fop-fonts) apply_fop_fonts "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	caret-fix) CARETFIX=1 apply_caretfix "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	zemberek-lazy) ZEMBEREKLAZY=1 apply_zemberek "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	buf-read) BUFREAD=1 apply_bufread "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	pdf-fresh) PDFFRESH=1 apply_pdffresh "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	line-spacing) LINESPACING=1 apply_linespacing "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	image-full) IMGFULL=1 apply_imagefull "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	image-fix) IMGFIX=1 apply_imagefix "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	bg-image) BGIMG=1 apply_bgimage "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	paste-image) apply_pasteimage "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	paste-rich) apply_pasterich "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	plain-paste) apply_plainpaste "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	image-resize) apply_imgresize "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	live-toggle) apply_livetoggle "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	antet) apply_antet "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	skin) SKIN=1 apply_skin "$SRC_APP_DIR/app/Contents/Java/editor-app.jar" ;;
	package) package ;; sign) sign ;; dmg) dmg ;; clean) clean ;; distclean) distclean ;;
	help|-h|--help) help ;;
	*) die "Bilinmeyen hedef: $1  (scripts/build.sh help)" ;;
esac
