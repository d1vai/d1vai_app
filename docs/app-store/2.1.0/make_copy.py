"""What's New for D1V 2.1.0 on iOS, one entry per App Store locale. Screenshots carry over."""
import json, pathlib

# locale: continue a Mac's sessions, approve and pair, fixes
COPY = {
"en-US": ["Cloud Computer: continue the coding sessions on your Mac from iPhone and iPad","Send messages, stop a turn and answer requests, over an end-to-end encrypted connection","Turn it on in D1V 2.1 for Mac, then pair with a code"],
"zh-Hans": ["云电脑：用 iPhone 和 iPad 继续 Mac 上的编程会话","发送消息、停止任务、处理请求，连接全程端到端加密","在 Mac 版 D1V 2.1 中打开开关，再用配对码连接"],
"zh-Hant": ["雲端電腦：用 iPhone 和 iPad 繼續 Mac 上的程式設計對話","傳送訊息、停止任務、處理請求，連線全程端對端加密","在 Mac 版 D1V 2.1 中開啟開關，再用配對碼連線"],
"ja": ["クラウドコンピュータ：MacのコーディングセッションをiPhoneとiPadで続行","メッセージ送信、停止、リクエストへの応答をエンドツーエンド暗号化で","Mac版D1V 2.1でオンにし、コードでペアリング"],
"ko": ["클라우드 컴퓨터: Mac의 코딩 세션을 iPhone과 iPad에서 이어서 진행","메시지 전송, 작업 중지, 요청 응답을 종단간 암호화로 연결","Mac용 D1V 2.1에서 켠 다음 코드로 페어링하세요"],
"de-DE": ["Cloud-Computer: Coding-Sitzungen deines Mac auf iPhone und iPad fortsetzen","Nachrichten senden, stoppen und Anfragen beantworten, Ende-zu-Ende-verschlüsselt","In D1V 2.1 für Mac einschalten, dann per Code koppeln"],
"fr-FR": ["Ordinateur cloud : poursuivez les sessions de code de votre Mac sur iPhone et iPad","Envoyez des messages, arrêtez et répondez aux demandes, avec chiffrement de bout en bout","Activez-le dans D1V 2.1 pour Mac, puis jumelez avec un code"],
"es-ES": ["Ordenador en la nube: continúa las sesiones de código de tu Mac en el iPhone y el iPad","Envía mensajes, detén tareas y responde a solicitudes con cifrado de extremo a extremo","Actívalo en D1V 2.1 para Mac y enlaza con un código"],
"it": ["Computer cloud: continua le sessioni di codice del Mac su iPhone e iPad","Invia messaggi, interrompi e rispondi alle richieste con crittografia end-to-end","Attivalo in D1V 2.1 per Mac, poi abbina con un codice"],
"pt-BR": ["Computador na nuvem: continue as sessões de código do seu Mac no iPhone e no iPad","Envie mensagens, interrompa e responda a solicitações com criptografia de ponta a ponta","Ative no D1V 2.1 para Mac e emparelhe com um código"],
"pt-PT": ["Computador na nuvem: continue as sessões de código do seu Mac no iPhone e no iPad","Envie mensagens, interrompa e responda a pedidos com encriptação ponto a ponto","Ative no D1V 2.1 para Mac e emparelhe com um código"],
"nl-NL": ["Cloudcomputer: ga op iPhone en iPad verder met de codeersessies op je Mac","Stuur berichten, stop taken en beantwoord verzoeken, end-to-end versleuteld","Zet het aan in D1V 2.1 voor Mac en koppel met een code"],
"sv": ["Molndator: fortsätt kodsessionerna på din Mac från iPhone och iPad","Skicka meddelanden, stoppa och svara på förfrågningar med totalsträckskryptering","Slå på i D1V 2.1 för Mac och parkoppla med en kod"],
"da": ["Cloudcomputer: fortsæt kodesessionerne på din Mac fra iPhone og iPad","Send beskeder, stop og besvar anmodninger med end-to-end-kryptering","Slå det til i D1V 2.1 til Mac, og par med en kode"],
"no": ["Skydatamaskin: fortsett kodeøktene på Mac-en fra iPhone og iPad","Send meldinger, stopp og svar på forespørsler med ende-til-ende-kryptering","Slå det på i D1V 2.1 for Mac, og koble til med en kode"],
"fi": ["Pilvitietokone: jatka Macisi koodausistuntoja iPhonessa ja iPadissa","Lähetä viestejä, pysäytä ja vastaa pyyntöihin päästä päähän salattuna","Ota käyttöön D1V 2.1:ssä Macilla ja muodosta pari koodilla"],
"pl": ["Komputer w chmurze: kontynuuj sesje kodowania z Maca na iPhonie i iPadzie","Wysyłaj wiadomości, zatrzymuj i odpowiadaj na prośby z szyfrowaniem end-to-end","Włącz w D1V 2.1 na Maca i sparuj kodem"],
"cs": ["Cloudový počítač: pokračujte v programování z Macu na iPhonu a iPadu","Posílejte zprávy, zastavujte a odpovídejte na žádosti s koncovým šifrováním","Zapněte v D1V 2.1 pro Mac a spárujte kódem"],
"hu": ["Felhőszámítógép: folytasd a Mac kódolási munkameneteit iPhone-on és iPaden","Üzenj, állíts le és válaszolj a kérésekre végpontok közötti titkosítással","Kapcsold be a D1V 2.1 Mac-verziójában, majd párosíts kóddal"],
"ro": ["Computer cloud: continuă sesiunile de cod de pe Mac pe iPhone și iPad","Trimite mesaje, oprește și răspunde la solicitări cu criptare end-to-end","Activează în D1V 2.1 pentru Mac, apoi asociază cu un cod"],
"el": ["Υπολογιστής cloud: συνεχίστε τις συνεδρίες κώδικα του Mac σε iPhone και iPad","Στείλτε μηνύματα, διακόψτε και απαντήστε σε αιτήματα με διατερματική κρυπτογράφηση","Ενεργοποιήστε το στο D1V 2.1 για Mac και κάντε σύζευξη με κωδικό"],
"tr": ["Bulut bilgisayar: Mac'inizdeki kodlama oturumlarını iPhone ve iPad'de sürdürün","Uçtan uca şifreli bağlantıyla mesaj gönderin, durdurun, istekleri yanıtlayın","Mac için D1V 2.1'de açın, ardından kodla eşleştirin"],
"ru": ["Облачный компьютер: продолжайте сеансы разработки с Mac на iPhone и iPad","Сообщения, остановка и ответы на запросы — со сквозным шифрованием","Включите в D1V 2.1 для Mac и подключитесь по коду"],
"uk": ["Хмарний комп’ютер: продовжуйте сеанси розробки з Mac на iPhone та iPad","Повідомлення, зупинка й відповіді на запити — з наскрізним шифруванням","Увімкніть у D1V 2.1 для Mac і під’єднайтеся за кодом"],
"ar-SA": ["الكمبيوتر السحابي: تابع جلسات البرمجة على Mac من iPhone وiPad","أرسل الرسائل وأوقف المهام وأجب عن الطلبات عبر اتصال مشفّر من طرف إلى طرف","فعّله في D1V 2.1 لنظام Mac ثم اقترن برمز"],
"he": ["מחשב ענן: המשיכו את סשני הקוד שב-Mac מה-iPhone ומה-iPad","שלחו הודעות, עצרו וענו לבקשות בהצפנה מקצה לקצה","הפעילו ב-D1V 2.1 ל-Mac וצמדו באמצעות קוד"],
"hi": ["क्लाउड कंप्यूटर: अपने Mac के कोडिंग सत्र iPhone और iPad पर जारी रखें","एंड-टू-एंड एन्क्रिप्शन के साथ संदेश भेजें, रोकें और अनुरोधों का जवाब दें","Mac के लिए D1V 2.1 में चालू करें, फिर कोड से जोड़ें"],
"bn-BD": ["ক্লাউড কম্পিউটার: iPhone ও iPad থেকে আপনার Mac-এর কোডিং সেশন চালিয়ে যান","এন্ড-টু-এন্ড এনক্রিপশনে বার্তা পাঠান, থামান ও অনুরোধের উত্তর দিন","Mac-এর D1V 2.1-এ চালু করুন, তারপর কোড দিয়ে যুক্ত করুন"],
"th": ["คลาวด์คอมพิวเตอร์: ทำเซสชันเขียนโค้ดบน Mac ต่อได้จาก iPhone และ iPad","ส่งข้อความ หยุดงาน และตอบคำขอ ผ่านการเข้ารหัสจากต้นทางถึงปลายทาง","เปิดใช้ใน D1V 2.1 สำหรับ Mac แล้วจับคู่ด้วยรหัส"],
"vi": ["Máy tính đám mây: tiếp tục các phiên lập trình trên Mac từ iPhone và iPad","Gửi tin nhắn, dừng và trả lời yêu cầu với mã hóa đầu cuối","Bật trong D1V 2.1 cho Mac rồi ghép đôi bằng mã"],
"id": ["Komputer cloud: lanjutkan sesi coding di Mac dari iPhone dan iPad","Kirim pesan, hentikan, dan jawab permintaan dengan enkripsi ujung ke ujung","Aktifkan di D1V 2.1 untuk Mac, lalu pasangkan dengan kode"],
"ms": ["Komputer awan: teruskan sesi pengekodan di Mac daripada iPhone dan iPad","Hantar mesej, hentikan dan jawab permintaan dengan penyulitan hujung ke hujung","Hidupkan dalam D1V 2.1 untuk Mac, kemudian gandingkan dengan kod"],
}

out = {k: {"whatsNew": "\n".join("• " + line for line in v)} for k, v in COPY.items()}
pathlib.Path(__file__).with_name("copy.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
print(len(out), "locales")
