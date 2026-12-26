"""What's New for D1V 2.2.0, per App Store locale and platform. Screenshots carry over.

iOS adds to the Cloud Computer notes of 2.1.0 (never released) a line about plans. The Mac App Store
build has no local agent: its notes are those of 2.0.9 (never released there) and the community fix.
"""
import json, pathlib

here = pathlib.Path(__file__).parent
cloud = json.loads((here.parent / "2.1.0/copy.json").read_text())
mac = json.loads((here.parent / "2.0.9/copy.json").read_text())

# locale: (iOS: plans, Mac: community fix)
NEW = {
"en-US": ("When the agent proposes a plan, read it, then start the work or ask for changes","Turning off Visible to Everyone now takes your shared post down"),
"zh-Hans": ("智能体给出计划后，可查看并开始执行，或让它修改","关闭“所有人可见”后，已分享的帖子会同时下架"),
"zh-Hant": ("智能體提出計畫後，可檢視並開始執行，或請它修改","關閉「所有人可見」後，已分享的貼文會同時下架"),
"ja": ("エージェントが計画を提案したら、確認して実行するか修正を依頼できます","「全員に公開」をオフにすると、共有した投稿も非公開になります"),
"ko": ("에이전트가 계획을 제안하면 확인한 뒤 실행하거나 수정을 요청하세요","‘모두에게 공개’를 끄면 공유한 게시물도 내려갑니다"),
"de-DE": ("Schlägt der Agent einen Plan vor, prüfe ihn, starte die Arbeit oder verlange Änderungen","Wird „Für alle sichtbar“ deaktiviert, wird auch dein geteilter Beitrag entfernt"),
"fr-FR": ("Quand l’agent propose un plan, lisez-le, puis lancez le travail ou demandez des changements","Désactiver « Visible par tous » retire désormais votre publication partagée"),
"es-ES": ("Cuando el agente proponga un plan, revísalo y empieza el trabajo o pide cambios","Al desactivar «Visible para todos», tu publicación compartida se retira"),
"it": ("Quando l’agente propone un piano, leggilo e avvia il lavoro o chiedi modifiche","Disattivando «Visibile a tutti» il post condiviso viene rimosso"),
"pt-BR": ("Quando o agente propuser um plano, leia e inicie o trabalho ou peça mudanças","Desativar “Visível para todos” agora remove sua publicação compartilhada"),
"pt-PT": ("Quando o agente propuser um plano, leia-o e inicie o trabalho ou peça alterações","Desativar “Visível para todos” passa a remover a sua publicação partilhada"),
"nl-NL": ("Stelt de agent een plan voor, lees het en start het werk of vraag om wijzigingen","‘Zichtbaar voor iedereen’ uitzetten haalt nu ook je gedeelde bericht offline"),
"sv": ("När agenten föreslår en plan kan du läsa den och starta arbetet eller be om ändringar","Stänger du av ”Synlig för alla” tas ditt delade inlägg nu bort"),
"da": ("Når agenten foreslår en plan, kan du læse den og starte arbejdet eller bede om ændringer","Slår du ”Synlig for alle” fra, fjernes dit delte opslag nu også"),
"no": ("Når agenten foreslår en plan, kan du lese den og starte arbeidet eller be om endringer","Slår du av «Synlig for alle», fjernes nå det delte innlegget ditt"),
"fi": ("Kun agentti ehdottaa suunnitelmaa, lue se ja aloita työ tai pyydä muutoksia","”Näkyy kaikille” -asetuksen poistaminen poistaa nyt myös jakamasi julkaisun"),
"pl": ("Gdy agent zaproponuje plan, przeczytaj go i rozpocznij pracę lub poproś o zmiany","Wyłączenie opcji „Widoczne dla wszystkich” usuwa teraz udostępniony wpis"),
"cs": ("Když agent navrhne plán, přečtěte si ho a spusťte práci, nebo požádejte o změny","Vypnutí volby „Viditelné pro všechny“ nyní stáhne váš sdílený příspěvek"),
"hu": ("Ha az ügynök tervet javasol, olvasd el, majd indítsd el a munkát vagy kérj módosítást","A „Mindenki számára látható” kikapcsolása mostantól a megosztott bejegyzést is leveszi"),
"ro": ("Când agentul propune un plan, citește-l, apoi pornește lucrul sau cere modificări","Dezactivarea opțiunii „Vizibil tuturor” retrage acum postarea distribuită"),
"el": ("Όταν ο agent προτείνει σχέδιο, διαβάστε το και ξεκινήστε την εργασία ή ζητήστε αλλαγές","Η απενεργοποίηση του «Ορατό σε όλους» αποσύρει πλέον και την κοινοποίησή σας"),
"tr": ("Aracı bir plan önerdiğinde okuyun, ardından işi başlatın veya değişiklik isteyin","“Herkese görünür” kapatıldığında paylaştığınız gönderi artık yayından kalkar"),
"ru": ("Когда агент предложит план, прочитайте его и запустите работу или попросите изменения","Если отключить «Видно всем», ваша опубликованная запись теперь снимается"),
"uk": ("Коли агент пропонує план, прочитайте його й почніть роботу або попросіть змін","Вимкнення «Видно всім» тепер знімає ваш поширений допис"),
"ar-SA": ("عندما يقترح الوكيل خطة، اقرأها ثم ابدأ العمل أو اطلب تعديلها","إيقاف «مرئي للجميع» يزيل الآن منشورك المُشارَك"),
"he": ("כשהסוכן מציע תוכנית, קראו אותה והתחילו בעבודה או בקשו שינויים","כיבוי „גלוי לכולם” מסיר עכשיו את הפוסט ששיתפתם"),
"hi": ("एजेंट योजना सुझाए तो उसे पढ़ें, फिर काम शुरू करें या बदलाव माँगें","“सबको दिखाई दे” बंद करने पर अब आपकी साझा पोस्ट हट जाती है"),
"bn-BD": ("এজেন্ট পরিকল্পনা দিলে পড়ে দেখুন, তারপর কাজ শুরু করুন বা পরিবর্তন চান","“সবার কাছে দৃশ্যমান” বন্ধ করলে এখন আপনার শেয়ার করা পোস্ট সরে যায়"),
"th": ("เมื่อเอเจนต์เสนอแผน ให้อ่านแล้วเริ่มงานหรือขอให้แก้ไข","ปิด “ให้ทุกคนเห็น” แล้ว โพสต์ที่แชร์จะถูกนำออก"),
"vi": ("Khi tác tử đề xuất kế hoạch, hãy đọc rồi bắt đầu làm hoặc yêu cầu chỉnh sửa","Tắt “Hiển thị với mọi người” giờ sẽ gỡ bài bạn đã chia sẻ"),
"id": ("Saat agen mengusulkan rencana, baca lalu mulai pekerjaan atau minta perubahan","Menonaktifkan “Terlihat oleh semua” kini menurunkan postingan yang Anda bagikan"),
"ms": ("Apabila ejen mencadangkan pelan, baca kemudian mulakan kerja atau minta perubahan","Mematikan “Boleh dilihat semua” kini menurunkan siaran yang anda kongsi"),
}

assert set(NEW) == set(cloud) == set(mac)
out = {}
for k, (plan, community) in NEW.items():
    first, send, turn_on = cloud[k]["whatsNew"].split("\n")
    old = mac[k]["whatsNew"].split("\n")
    out[k] = {
        "whatsNew": "\n".join([first, "• " + plan, send, turn_on.replace("2.1", "2.2")]),
        "whatsNewMac": "\n".join(old[:3] + ["• " + community] + old[3:]),
    }
(here / "copy.json").write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
print(len(out), "locales")
