"""What's New for D1V 2.0.9, one entry per App Store locale. Screenshots carry over from 2.0.3."""
import json, pathlib

# locale: sign-in, keep conversation, keep reading place, fixes
COPY = {
"en-US": ["A clearer sign-in screen, with Apple and Google first","Switch model or engine and keep the same conversation","Your reading position stays put while the transcript grows","Fixes and polish in chat and project switching"],
"zh-Hans": ["登录页更清爽，Apple 和 Google 登录放在首位","切换模型或引擎后继续原来的对话","对话增长时，阅读位置保持不动","修复并打磨聊天与项目切换体验"],
"zh-Hant": ["登入頁更清爽，Apple 與 Google 登入放在首位","切換模型或引擎後延續原本的對話","對話增加時，閱讀位置保持不動","修正並改善聊天與專案切換體驗"],
"ja": ["サインイン画面を整理し、AppleとGoogleを先頭に","モデルやエンジンを切り替えても会話を継続","会話が増えても読んでいる位置を維持","チャットとプロジェクト切り替えの修正と改善"],
"ko": ["Apple과 Google을 먼저 보여주는 깔끔한 로그인 화면","모델이나 엔진을 바꿔도 대화가 이어집니다","대화가 늘어나도 읽던 위치 유지","채팅과 프로젝트 전환 수정 및 개선"],
"de-DE": ["Übersichtlichere Anmeldung mit Apple und Google zuerst","Modell oder Engine wechseln und die Unterhaltung behalten","Deine Leseposition bleibt, während der Verlauf wächst","Korrekturen im Chat und beim Projektwechsel"],
"fr-FR": ["Écran de connexion plus clair, Apple et Google en premier","Changez de modèle ou de moteur sans perdre la conversation","Votre position de lecture reste en place","Corrections du chat et du changement de projet"],
"es-ES": ["Inicio de sesión más claro, con Apple y Google primero","Cambia de modelo o motor sin perder la conversación","Tu posición de lectura se mantiene","Correcciones en el chat y al cambiar de proyecto"],
"it": ["Accesso più chiaro, con Apple e Google in primo piano","Cambia modello o motore senza perdere la conversazione","La posizione di lettura resta ferma","Correzioni alla chat e al cambio di progetto"],
"pt-BR": ["Tela de login mais clara, com Apple e Google primeiro","Troque de modelo ou motor sem perder a conversa","Sua posição de leitura permanece no lugar","Correções no chat e na troca de projetos"],
"pt-PT": ["Ecrã de início de sessão mais claro, com Apple e Google primeiro","Mude de modelo ou motor sem perder a conversa","A posição de leitura mantém-se","Correções no chat e na mudança de projetos"],
"nl-NL": ["Duidelijker inlogscherm met Apple en Google bovenaan","Wissel van model of engine en houd hetzelfde gesprek","Je leespositie blijft staan","Verbeteringen in chat en het wisselen van project"],
"sv": ["Tydligare inloggning med Apple och Google först","Byt modell eller motor och behåll konversationen","Din läsposition ligger kvar","Rättningar i chatten och vid projektbyte"],
"da": ["Tydeligere login med Apple og Google først","Skift model eller motor og behold samtalen","Din læseposition bliver stående","Rettelser i chat og projektskift"],
"no": ["Ryddigere innlogging med Apple og Google først","Bytt modell eller motor og behold samtalen","Leseposisjonen din blir stående","Rettelser i chat og prosjektbytte"],
"fi": ["Selkeämpi kirjautuminen, Apple ja Google ensin","Vaihda mallia tai moottoria, keskustelu jatkuu","Lukukohtasi pysyy paikallaan","Korjauksia keskusteluun ja projektin vaihtoon"],
"pl": ["Czytelniejszy ekran logowania z Apple i Google na początku","Zmień model lub silnik i kontynuuj tę samą rozmowę","Miejsce czytania pozostaje bez zmian","Poprawki czatu i przełączania projektów"],
"cs": ["Přehlednější přihlášení s Applem a Googlem na prvním místě","Změňte model nebo engine a pokračujte v konverzaci","Místo, kde čtete, zůstává na svém","Opravy chatu a přepínání projektů"],
"hu": ["Átláthatóbb bejelentkezés, elöl az Apple és a Google","Válts modellt vagy motort, a beszélgetés megmarad","Az olvasási pozíció a helyén marad","Javítások a csevegésben és a projektváltásban"],
"ro": ["Ecran de autentificare mai clar, cu Apple și Google primele","Schimbă modelul sau motorul fără să pierzi conversația","Poziția de citire rămâne pe loc","Remedieri în chat și la schimbarea proiectului"],
"el": ["Πιο καθαρή οθόνη σύνδεσης, με Apple και Google πρώτα","Αλλάξτε μοντέλο ή μηχανή και συνεχίστε τη συνομιλία","Η θέση ανάγνωσης μένει σταθερή","Διορθώσεις στη συνομιλία και την αλλαγή έργου"],
"tr": ["Apple ve Google'ı öne alan daha sade giriş ekranı","Model veya motor değiştirin, sohbet devam etsin","Okuduğunuz yer sabit kalır","Sohbet ve proje geçişinde düzeltmeler"],
"ru": ["Более понятный экран входа: Apple и Google — первыми","Меняйте модель или движок, не теряя разговор","Место чтения не сбивается","Исправления в чате и при смене проектов"],
"uk": ["Зрозуміліший екран входу: Apple і Google — першими","Змінюйте модель або рушій, зберігаючи розмову","Місце читання не збивається","Виправлення в чаті та під час зміни проєктів"],
"ar-SA": ["شاشة دخول أوضح مع Apple وGoogle أولاً","بدّل النموذج أو المحرك وواصل المحادثة نفسها","يبقى موضع القراءة ثابتاً","إصلاحات في المحادثة والتنقل بين المشاريع"],
"he": ["מסך כניסה ברור יותר, עם Apple ו-Google בראש","החליפו מודל או מנוע והמשיכו באותה שיחה","מיקום הקריאה נשאר במקומו","תיקונים בצ'אט ובמעבר בין פרויקטים"],
"hi": ["साफ़ साइन-इन स्क्रीन, Apple और Google सबसे पहले","मॉडल या इंजन बदलें और वही बातचीत जारी रखें","पढ़ने की जगह बनी रहती है","चैट और प्रोजेक्ट बदलने में सुधार"],
"bn-BD": ["আরও পরিষ্কার সাইন-ইন স্ক্রিন, শুরুতে Apple ও Google","মডেল বা ইঞ্জিন বদলান, একই কথোপকথন চলবে","পড়ার জায়গা স্থির থাকে","চ্যাট ও প্রজেক্ট বদলানোর সংশোধন"],
"th": ["หน้าลงชื่อเข้าใช้ชัดเจนขึ้น Apple และ Google อยู่ก่อน","สลับโมเดลหรือเอนจินแล้วคุยต่อได้ในบทสนทนาเดิม","ตำแหน่งที่อ่านอยู่จะไม่เลื่อนไป","แก้ไขการแชตและการสลับโปรเจกต์"],
"vi": ["Màn hình đăng nhập rõ hơn, ưu tiên Apple và Google","Đổi mô hình hoặc engine, vẫn giữ cuộc trò chuyện","Vị trí đang đọc được giữ nguyên","Sửa lỗi trò chuyện và chuyển dự án"],
"id": ["Layar masuk lebih jelas, Apple dan Google di depan","Ganti model atau mesin, percakapan tetap berlanjut","Posisi baca tetap di tempatnya","Perbaikan pada obrolan dan perpindahan proyek"],
"ms": ["Skrin log masuk lebih jelas, Apple dan Google didahulukan","Tukar model atau enjin, perbualan diteruskan","Kedudukan bacaan kekal","Pembaikan pada sembang dan pertukaran projek"],
}

out = {k: {"whatsNew": "\n".join("• " + line for line in v)} for k, v in COPY.items()}
pathlib.Path(__file__).with_name("copy.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
print(len(out), "locales")
