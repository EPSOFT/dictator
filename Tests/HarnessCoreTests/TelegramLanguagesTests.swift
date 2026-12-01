import XCTest
@testable import HarnessCore

enum PhrasebookFixture {
    static let answers: [String: String] = [
        "ru": #"""
        {"unread": ["что я пропустил", "что я пропустила", "что нового", "непрочитанные", "непрочитанные сообщения", "покажи непрочитанные", "покажи непрочитанные сообщения", "мои непрочитанные", "покажи мои непрочитанные сообщения", "что нового в телеграме", "есть непрочитанные", "непрочитанные в телеграме", "покажи что я пропустил"],
         "unread_count": ["сколько непрочитанных", "сколько у меня непрочитанных", "сколько непрочитанных сообщений", "сколько у меня непрочитанных сообщений", "сколько непрочитанных чатов"],
         "chats": ["мои чаты", "покажи мои чаты", "список чатов", "покажи список чатов", "покажи чаты", "мои переписки"],
         "messages": ["покажи последние {n} сообщений из {chat}", "последние {n} сообщений из {chat}", "покажи последние {n} сообщений от {chat}", "последние {n} сообщений от {chat}", "дай последние {n} сообщений из {chat}", "последние сообщения из {chat}", "последние сообщения от {chat}", "покажи последние сообщения из {chat}", "покажи последние сообщения от {chat}", "последние {n} сообщений в чате {chat}", "дай {n} последних сообщений из {chat}"],
         "last_message": ["последнее сообщение от {chat}", "последнее сообщение из {chat}", "покажи последнее сообщение от {chat}", "покажи последнее сообщение из {chat}"],
         "unread_in": ["непрочитанные из {chat}", "непрочитанные от {chat}", "непрочитанные в {chat}", "непрочитанные сообщения от {chat}", "непрочитанные сообщения из {chat}"],
         "words": ["сообщение", "сообщения", "сообщений", "чат", "чаты", "чатов", "чате", "непрочитанные", "непрочитанных", "пропустил", "пропустила", "переписка"],
         "telegram": ["телеграм", "телеграмм", "телеграме", "телега", "тг"]}
        """#,
        "uk": #"""
        {"unread": ["що я пропустив", "що я пропустила", "що нового", "непрочитані", "непрочитані повідомлення", "покажи непрочитані", "покажи непрочитані повідомлення", "мої непрочитані повідомлення"],
         "unread_count": ["скільки непрочитаних", "скільки в мене непрочитаних", "скільки непрочитаних повідомлень"],
         "chats": ["мої чати", "покажи мої чати", "список чатів"],
         "messages": ["покажи останні {n} повідомлень з {chat}", "останні {n} повідомлень з {chat}", "останні {n} повідомлень від {chat}", "останні повідомлення з {chat}", "останні повідомлення від {chat}", "покажи останні повідомлення від {chat}"],
         "last_message": ["останнє повідомлення від {chat}", "останнє повідомлення з {chat}"],
         "unread_in": ["непрочитані з {chat}", "непрочитані від {chat}", "непрочитані повідомлення від {chat}"],
         "words": ["повідомлення", "повідомлень", "чат", "чати", "чатів", "непрочитані", "непрочитаних", "пропустив"],
         "telegram": ["телеграм", "телеграмі"]}
        """#,
        "es": #"""
        {"unread": ["qué me perdí", "que me perdí", "mensajes no leídos", "mensajes sin leer", "muéstrame los mensajes no leídos", "mis mensajes no leídos", "chats no leídos", "hay mensajes sin leer"],
         "unread_count": ["cuántos mensajes no leídos tengo", "cuántos mensajes sin leer tengo", "cuántos mensajes no leídos"],
         "chats": ["mis chats", "muéstrame mis chats", "lista mis chats", "mis conversaciones"],
         "messages": ["muéstrame los últimos {n} mensajes de {chat}", "últimos {n} mensajes de {chat}", "los últimos mensajes de {chat}", "últimos mensajes de {chat}", "muéstrame los últimos mensajes de {chat}"],
         "last_message": ["el último mensaje de {chat}", "último mensaje de {chat}", "muéstrame el último mensaje de {chat}"],
         "unread_in": ["mensajes no leídos de {chat}", "no leídos de {chat}", "mensajes sin leer de {chat}"],
         "words": ["mensaje", "mensajes", "chat", "chats", "conversación", "conversaciones", "leídos"],
         "telegram": ["telegram"]}
        """#,
        "de": #"""
        {"unread": ["was habe ich verpasst", "ungelesene nachrichten", "zeig mir ungelesene nachrichten", "zeig ungelesene nachrichten", "meine ungelesenen nachrichten", "ungelesene", "ungelesen", "ungelesene chats", "ungelesene in telegram"],
         "unread_count": ["wie viele ungelesene nachrichten", "wie viele ungelesene nachrichten habe ich", "wie viele ungelesene"],
         "chats": ["meine chats", "zeig meine chats", "zeige meine chats", "liste meine chats", "meine unterhaltungen"],
         "messages": ["zeig mir die letzten {n} nachrichten aus {chat}", "die letzten {n} nachrichten aus {chat}", "letzte {n} nachrichten von {chat}", "letzte nachrichten aus {chat}", "letzte nachrichten von {chat}", "zeig mir die letzten nachrichten von {chat}"],
         "last_message": ["letzte nachricht von {chat}", "die letzte nachricht von {chat}", "zeig mir die letzte nachricht von {chat}"],
         "unread_in": ["ungelesene nachrichten von {chat}", "ungelesene nachrichten aus {chat}", "ungelesene von {chat}"],
         "words": ["nachricht", "nachrichten", "chat", "chats", "ungelesen", "ungelesene", "ungelesenen", "verpasst", "unterhaltung"],
         "telegram": ["telegram"]}
        """#,
        "ja": #"""
        {"unread": ["未読メッセージ", "未読メッセージを見せて", "未読を見せて", "未読のメッセージ", "未読メッセージを表示して", "未読メッセージはありますか", "何か見逃した"],
         "unread_count": ["未読は何件", "未読メッセージは何件", "未読メッセージは何件ありますか", "未読件数"],
         "chats": ["チャット一覧", "チャット一覧を見せて", "トーク一覧"],
         "messages": ["{chat}の最新メッセージを{n}件見せて", "{chat}の最新メッセージを見せて", "{chat}の最新メッセージ", "{chat}のメッセージを{n}件見せて"],
         "last_message": ["{chat}の最後のメッセージ", "{chat}の最後のメッセージを見せて"],
         "unread_in": ["{chat}の未読メッセージ", "{chat}の未読を見せて"],
         "words": ["メッセージ", "チャット", "未読", "トーク"],
         "telegram": ["テレグラム"]}
        """#,
        "ar": #"""
        {"unread": ["الرسائل غير المقروءة", "رسائل غير مقروءة", "اعرض الرسائل غير المقروءة", "المحادثات غير المقروءة", "ماذا فاتني", "هل لدي رسائل غير مقروءة", "أرني الرسائل غير المقروءة"],
         "unread_count": ["كم رسالة غير مقروءة", "كم عدد الرسائل غير المقروءة", "كم رسالة غير مقروءة لدي"],
         "chats": ["محادثاتي", "اعرض محادثاتي", "قائمة المحادثات"],
         "messages": ["اعرض آخر {n} رسائل من {chat}", "آخر {n} رسائل من {chat}", "آخر الرسائل من {chat}", "اعرض آخر الرسائل من {chat}"],
         "last_message": ["آخر رسالة من {chat}", "اعرض آخر رسالة من {chat}"],
         "unread_in": ["الرسائل غير المقروءة من {chat}", "رسائل {chat} غير المقروءة"],
         "words": ["رسالة", "رسائل", "الرسائل", "محادثة", "محادثات", "مقروءة", "المقروءة"],
         "telegram": ["تيليجرام", "تلغرام", "تلجرام"]}
        """#
    ]

    static func phrasebook(_ languages: [String] = ["ru", "uk", "es", "de", "ja", "ar"]) -> TelegramPhrasebook {
        let phrasebook = TelegramPhrasebook(url: nil)
        for language in languages {
            phrasebook.generate(language) { _, _ in .success(answers[language] ?? "") }
        }
        return phrasebook
    }
}

final class TelegramPhrasebookTests: XCTestCase {
    let names = [
        TelegramChatNames.Name(title: "Work", person: false),
        TelegramChatNames.Name(title: "Family", person: false),
        TelegramChatNames.Name(title: "Работа", person: false),
        TelegramChatNames.Name(title: "Мама", person: true),
        TelegramChatNames.Name(title: "Анна Петрова", person: true),
        TelegramChatNames.Name(title: "Олена", person: true),
        TelegramChatNames.Name(title: "Робота", person: false),
        TelegramChatNames.Name(title: "Familie", person: false),
        TelegramChatNames.Name(title: "田中", person: true),
        TelegramChatNames.Name(title: "أحمد", person: true),
        TelegramChatNames.Name(title: "Избранное", person: false)
    ]

    func testGeneratedPhrasesAreCheckedBeforeTheyAreUsed() {
        for (language, answer) in PhrasebookFixture.answers {
            let parsed = TelegramPhrasebook.parse(answer, language: language)
            XCTAssertNotNil(parsed, language)
            XCTAssertGreaterThan(parsed?.phrases.count ?? 0, 15, language)
        }
        XCTAssertNil(TelegramPhrasebook.parse(PhrasebookFixture.answers["ru"]!, language: "de"), "phrases in another language than the one asked for are thrown away")
        XCTAssertNil(TelegramPhrasebook.parse("I can't help with that", language: "ru"))
        let mixed = TelegramPhrasebook.parse(#"{"unread": ["что я пропустил", "show unread", "непрочитанные {chat}"], "messages": ["последние сообщения", "последние сообщения из {chat} и {chat}", "последние сообщения из {chat}"], "chats": ["мои чаты", "последние сообщения из чата"]}"#, language: "ru")
        let kinds = Dictionary(uniqueKeysWithValues: (mixed?.phrases ?? []).map { ($0.key, $0.kind) })
        XCTAssertEqual(kinds, ["что я пропустил": .unread, "последние сообщения из {chat}": .messages, "мои чаты": .chats, "последние сообщения из чата": .chats], "Latin phrases in a Cyrillic list, a bare list with a chat and a chat list without one are dropped")
        let conflicted = TelegramPhrasebook.parse(#"{"unread": ["что нового", "мои чаты"], "chats": ["мои чаты", "список чатов"]}"#, language: "ru")
        XCTAssertFalse(conflicted?.phrases.contains { $0.key == "мои чаты" } ?? true, "a phrase listed under two requests is used for neither")
    }

    func testTheFirstRequestInTheUsersLanguageIsAnsweredWithoutAModel() {
        let phrasebook = PhrasebookFixture.phrasebook()
        let cases: [(String, TelegramIntent)] = [
            ("что я пропустил?", .unread),
            ("Что я пропустила", .unread),
            ("непрочитанные", .unread),
            ("сколько у меня непрочитанных", .unreadCount),
            ("мои чаты", .listChats),
            ("покажи последние 100 сообщений из Работы", .lastMessages(chat: "Работа", count: 100)),
            ("последние 10 сообщений в чате Работа", .lastMessages(chat: "Работа", count: 10)),
            ("дай 30 последних сообщений из «Работа»", .lastMessages(chat: "Работа", count: 30)),
            ("последнее сообщение от Анны", .lastMessages(chat: "Анна Петрова", count: 1)),
            ("последнее сообщение из Избранного", .lastMessages(chat: "Избранное", count: 1)),
            ("покажи последние сообщения от мамы", .lastMessages(chat: "Мама", count: 20)),
            ("непрочитанные от Мамы", .unreadIn(chat: "Мама")),
            ("що я пропустив", .unread),
            ("скільки непрочитаних повідомлень", .unreadCount),
            ("останні 40 повідомлень від Олени", .lastMessages(chat: "Олена", count: 40)),
            ("покажи останні 5 повідомлень з Роботи", .lastMessages(chat: "Робота", count: 5)),
            ("¿Qué me perdí?", .unread),
            ("mensajes no leídos", .unread),
            ("cuántos mensajes no leídos tengo", .unreadCount),
            ("muéstrame los últimos 20 mensajes de Family", .lastMessages(chat: "Family", count: 20)),
            ("último mensaje de Work", .lastMessages(chat: "Work", count: 1)),
            ("Was habe ich verpasst?", .unread),
            ("ungelesene Nachrichten", .unread),
            ("Ungelesen?", .unread),
            ("wie viele ungelesene Nachrichten habe ich", .unreadCount),
            ("Meine Chats", .listChats),
            ("zeig mir die letzten 50 Nachrichten aus Work", .lastMessages(chat: "Work", count: 50)),
            ("ungelesene Nachrichten von Familie", .unreadIn(chat: "Familie")),
            ("未読メッセージを見せて", .unread),
            ("未読は何件？", .unreadCount),
            ("チャット一覧", .listChats),
            ("Workの最新メッセージを10件見せて", .lastMessages(chat: "Work", count: 10)),
            ("田中の最新メッセージを3件見せて", .lastMessages(chat: "田中", count: 3)),
            ("الرسائلُ غيرُ المقروءةِ؟", .unread),
            ("كم رسالة غير مقروءة", .unreadCount),
            ("محادثاتي", .listChats),
            ("اعرض آخر ١٠ رسائل من Work", .lastMessages(chat: "Work", count: 10)),
            ("آخر رسالة من أحمد", .lastMessages(chat: "أحمد", count: 1))
        ]
        for (text, expected) in cases {
            XCTAssertEqual(phrasebook.intent(text, names: names)?.intent, expected, text)
        }
    }

    func testAnythingMoreThanAKnownRequestIsLeftToTheRouterAndTheAgent() {
        let phrasebook = PhrasebookFixture.phrasebook()
        for text in [
            "что я пропустил на встрече", "непрочитанные письма", "покажи последние 10 сообщений из Работы и перескажи", "напиши Маме что я опоздаю",
            "перешли последнее сообщение от Мамы в Работу", "последние сообщения от меня", "сообщай о непрочитанных", "не непрочитанные", "непрочитанные в ВК",
            "покажи последние 10 сообщений из Работы и Мамы", "последние 1000 сообщений из Работы", "последние 10 сообщений из Ленинграда",
            "що я пропустив на зустрічі", "mensajes no leídos en IG", "resume los mensajes no leídos", "qué me perdí en la reunión",
            "fasse ungelesene zusammen", "ungelesene E-Mails", "was habe ich in der Besprechung verpasst", "lösche meine Chats", "meine Chats mit Anna",
            "未読メッセージを要約して", "ははの未読メッセージ", "未読メッセージを見せて、それから返信して", "رسائل كمال غير المقروءة", "الرسالة غير مقروءة",
            "Workの最新メッセージを要約して", "hello there", "мама"
        ] {
            XCTAssertNil(phrasebook.intent(text, names: names), text)
        }
    }

    func testARequestTheRouterSortedIsAnsweredWithoutAModelNextTimeInAnyLanguage() {
        let phrasebook = TelegramPhrasebook(url: nil)
        let lessons: [(String, TelegramIntent, String, TelegramIntent)] = [
            ("покажи 30 свежих сообщений от Анны", .lastMessages(chat: "Анна Петрова", count: 30), "покажи 5 свежих сообщений от Мамы", .lastMessages(chat: "Мама", count: 5)),
            ("глянь непрочитанное у Мамы", .unreadIn(chat: "Мама"), "глянь непрочитанное у Работы", .unreadIn(chat: "Работа")),
            ("виведи 40 свіжих повідомлень від Олени", .lastMessages(chat: "Олена", count: 40), "виведи 7 свіжих повідомлень від Роботи", .lastMessages(chat: "Робота", count: 7)),
            ("enséñame 15 mensajes recientes de Family", .lastMessages(chat: "Family", count: 15), "enséñame 3 mensajes recientes de Work", .lastMessages(chat: "Work", count: 3)),
            ("hol mir die neuesten 20 Nachrichten aus Work", .lastMessages(chat: "Work", count: 20), "hol mir die neuesten 8 Nachrichten aus Familie", .lastMessages(chat: "Familie", count: 8)),
            ("Familyの新着メッセージを5件", .lastMessages(chat: "Family", count: 5), "Workの新着メッセージを12件", .lastMessages(chat: "Work", count: 12)),
            ("أرني أحدث 10 رسائل في Work", .lastMessages(chat: "Work", count: 10), "أرني أحدث 4 رسائل في Family", .lastMessages(chat: "Family", count: 4)),
            ("какие новости в телеге", .unread, "какие новости в телеге", .unread)
        ]
        for (taught, intent, asked, expected) in lessons {
            XCTAssertNil(phrasebook.intent(asked, names: names), "nothing is known before the router sorted it: \(asked)")
            XCTAssertNotNil(phrasebook.learn(taught, intent: intent, names: names), taught)
            XCTAssertEqual(phrasebook.intent(asked, names: names)?.intent, expected, asked)
        }
        XCTAssertNil(phrasebook.intent("покажи 5 свежих сообщений от Мамы и Анны", names: names), "a learned phrase is matched whole")
        XCTAssertNil(phrasebook.learn("найди счёт в Работе", intent: .search(query: "счёт", chat: "Работа"), names: names), "searches carry free words and are always sorted by the router")
        XCTAssertNil(phrasebook.learn("последние 30 сообщений", intent: .lastMessages(chat: "Работа", count: 30), names: names), "a chat that isn't in the message isn't learned")
        XCTAssertNil(phrasebook.learn("15 последних из 30 сообщений Работы", intent: .lastMessages(chat: "Работа", count: 15), names: names), "two numbers can't be told apart")
        XCTAssertNotNil(phrasebook.learn("свежак", intent: .unread, names: names))
        XCTAssertNil(phrasebook.learn("свежак", intent: .listChats, names: names))
        XCTAssertNil(phrasebook.intent("свежак", names: names), "a phrase sorted two ways goes back to the router for good")
        XCTAssertNil(phrasebook.learn("свежак", intent: .unread, names: names))
    }

    func testPhrasesSurviveARestartAndLanguagesAreAskedForOnce() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phrases-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = TelegramPhrasebook(url: url)
        first.selected = "ru-RU"
        XCTAssertEqual(first.wanted(), ["ru"], "Telegram's own language is prepared before the first message")
        XCTAssertNotNil(first.learn("глянь непрочитанное у Мамы", intent: .unreadIn(chat: "Мама"), names: names))
        XCTAssertEqual(first.observe("zeig mir bitte die Nachrichten von gestern"), "de")
        XCTAssertFalse(first.wanted().contains("de"), "one message isn't enough to prepare a language")
        _ = first.observe("wie spät ist es in Berlin")
        XCTAssertEqual(Set(first.wanted()), ["ru", "de"])
        XCTAssertEqual(first.observe("what's the weather in Paris tomorrow"), "en")
        _ = first.observe("and in London?")
        XCTAssertFalse(first.wanted().contains("en"), "English is built in")
        XCTAssertTrue(first.beginGenerating("ru"))
        XCTAssertFalse(first.beginGenerating("ru"), "one generation per language at a time")
        XCTAssertEqual(first.generate("ru") { _, _ in .failure(HarnessFailure("offline")) }, 0)
        XCTAssertFalse(first.wanted().contains("ru"), "a failed generation waits before it is tried again")
        first.generate("de") { _, _ in .success(PhrasebookFixture.answers["de"]!) }
        let second = TelegramPhrasebook(url: url)
        XCTAssertEqual(second.selected, "ru")
        XCTAssertEqual(second.intent("glянь непрочитанное у Мамы", names: names)?.intent, nil)
        XCTAssertEqual(second.intent("глянь непрочитанное у Мамы", names: names)?.intent, .unreadIn(chat: "Мама"))
        XCTAssertEqual(second.intent("ungelesene Nachrichten", names: names)?.intent, .unread)
        XCTAssertNotNil(second.language("de")?.generated)
        XCTAssertFalse(second.wanted().contains("de"))
    }

    func testTheRouterIsAskedAboutTelegramWordsOfTheUsersLanguages() {
        let phrasebook = PhrasebookFixture.phrasebook()
        for text in ["где мои сообщения", "что пишут в чате", "нові повідомлення", "algún mensaje nuevo", "neue Nachrichten?", "メッセージある？", "هل وصلتني رسالة", "что нового в тг"] {
            XCTAssertTrue(phrasebook.mayBeAboutTelegram(text), text)
        }
        for text in ["какая погода завтра в Москве", "напомни купить хлеб завтра утром пожалуйста", "¿qué tiempo hace mañana en Madrid?", "wie spät ist es in Berlin gerade", "明日の天気を教えてください"] {
            XCTAssertFalse(phrasebook.mayBeAboutTelegram(text), text)
        }
        let fresh = TelegramPhrasebook(url: nil)
        XCTAssertTrue(fresh.mayBeAboutTelegram("hay algún mensaje nuevo para mí"), "a language with no words yet lets short messages reach the router, which learns them")
        XCTAssertFalse(fresh.mayBeAboutTelegram("what is the weather like"), "English words are built in")
        XCTAssertTrue(phrasebook.namesTelegram("что нового в тг"))
        XCTAssertFalse(phrasebook.namesTelegram("что нового на работе"))
    }

    func testFindingAKnownRequestIsFastInEveryLanguage() {
        let phrasebook = PhrasebookFixture.phrasebook()
        var many = names
        for index in 0 ..< 600 {
            many.append(TelegramChatNames.Name(title: "Contact \(index) Person", person: true))
        }
        let corpus: [(String, String)] = [
            ("en", "what's new in my unread messages today"), ("ru", "покажи последние 100 сообщений из Работы"), ("ru", "что я пропустил"),
            ("uk", "останні 40 повідомлень від Олени"), ("es", "muéstrame los últimos 20 mensajes de Family"), ("de", "zeig mir die letzten 50 Nachrichten aus Work"),
            ("ja", "Workの最新メッセージを10件見せて"), ("ar", "اعرض آخر 10 رسائل من Work")
        ]
        var report: [String] = []
        for (language, text) in corpus {
            _ = phrasebook.intent(text, names: many)
            let rounds = 20
            let started = Date()
            for _ in 0 ..< rounds {
                _ = phrasebook.intent(text, names: many)
            }
            let milliseconds = Date().timeIntervalSince(started) * 1000 / Double(rounds)
            report.append("\(language) \(String(format: "%.2f", milliseconds)) ms")
            XCTAssertLessThan(milliseconds, 60, "\(language): \(text)")
        }
        print("PHRASEBOOK latency with \(many.count) chat names (debug build): " + report.joined(separator: ", "))
    }
}

final class TextLanguageTests: XCTestCase {
    func testTheLanguageComesFromTheTextItself() {
        let cases = ["что я пропустил вчера вечером": "ru", "що я пропустив учора ввечері": "uk", "¿qué me perdí ayer por la noche?": "es", "was habe ich gestern Abend verpasst": "de", "昨日の夜に何を見逃しましたか": "ja", "ماذا فاتني الليلة الماضية": "ar", "what did I miss last night": "en"]
        for (text, language) in cases {
            XCTAssertEqual(TextLanguage.detect(text).map(TextLanguage.base), language, text)
        }
        XCTAssertEqual(TextLanguage.name("uk"), "Ukrainian")
        XCTAssertEqual(TextLanguage.script("ru"), "Cyrl")
        XCTAssertEqual(TextLanguage.script("de"), "Latn")
    }

    func testFunctionWordsComeFromTheLanguageNotFromALists() {
        let russian = TextLanguage.functionWords(in: "что мне делать с моими сообщениями или с чатом")
        XCTAssertTrue(russian.isSuperset(of: ["мне", "или", "с"]), "\(russian)")
        XCTAssertFalse(russian.contains("сообщениями"))
        let english = TextLanguage.functionWords(in: "show me the messages from Anna and Ben")
        XCTAssertTrue(english.isSuperset(of: ["me", "the", "from", "and"]), "\(english)")
        XCTAssertFalse(english.contains("messages"))
        let french = TextLanguage.functionWords(in: "montre-moi les messages de Anna et Ben")
        XCTAssertTrue(french.contains("les") && french.contains("et"), "\(french)")
        XCTAssertTrue(TextLanguage.functionWords(in: "zeig mir die Nachrichten").isEmpty, "a language NaturalLanguage can't tag keeps every word")
    }

    func testTelegramIsRecognizedByHowItSoundsInAnyScript() {
        for text in ["what's unread in Telegram", "что нового в телеграме", "телеграмм", "テレグラムの未読", "텔레그램 안 읽은", "Telegram'da okunmamış", "تلگرام", "تيليجرام", "טלגרם", "τελεγκραμ", "टेलीग्राम"] {
            XCTAssertTrue(TelegramVocabulary.namesTelegram(text), text)
        }
        for text in ["send a telegraph", "a telescope", "the telegraphic style", "telemetry", "what's unread in my inbox", "tell them"] {
            XCTAssertFalse(TelegramVocabulary.namesTelegram(text), text)
        }
    }

    func testChatNamesMatchInflectedFormsWithoutEndingTables() {
        let names = [
            TelegramChatNames.Name(title: "Работа", person: false),
            TelegramChatNames.Name(title: "Женя", person: true),
            TelegramChatNames.Name(title: "Надя", person: true),
            TelegramChatNames.Name(title: "Олена", person: true),
            TelegramChatNames.Name(title: "Work", person: false),
            TelegramChatNames.Name(title: "Anna", person: true),
            TelegramChatNames.Name(title: "Mark", person: true),
            TelegramChatNames.Name(title: "Familie", person: false),
            TelegramChatNames.Name(title: "أحمد", person: true),
            TelegramChatNames.Name(title: "田中", person: true)
        ]
        let found: [(String, [String])] = [
            ("последние сообщения из работы", ["Работа"]),
            ("покажи сообщения от Жени", ["Женя"]),
            ("повідомлення від Олени", ["Олена"]),
            ("näytä viestit Workista", ["Work"]),
            ("Work'ten son mesajlar", ["Work"]),
            ("dernier message d'Anna", ["Anna"]),
            ("Annas letzte Nachricht", ["Anna"]),
            ("Nachrichten aus der Familie", ["Familie"]),
            ("mensajes de Anna", ["Anna"]),
            ("آخر رسالة من أحمد", ["أحمد"]),
            ("田中さんのメッセージ", ["田中"])
        ]
        for (text, expected) in found {
            XCTAssertEqual(TelegramChatNames.mentions(of: names, in: text), expected, text)
        }
        for text in ["надо купить хлеб", "Надо купить хлеб", "Word count", "market prices", "working on the workflow", "Familiar faces", "Marketing plan for Q3"] {
            XCTAssertEqual(TelegramChatNames.mentions(of: names, in: text), [], "an ordinary word, or one that starts a message, isn't a name with an ending: \(text)")
        }
    }

    func testLookalikeLettersAreComparedThroughTheirLatinForm() {
        XCTAssertTrue(TelegramFastPath.resembles("Мама", "Mama"))
        XCTAssertTrue(TelegramFastPath.resembles("Работа", "Rabota"))
        XCTAssertTrue(TelegramFastPath.resembles("Zürich Team", "zurich"))
        XCTAssertFalse(TelegramFastPath.resembles("Работа", "Семья"))
    }
}
