import XCTest
@testable import Reading

/// 橘读逻辑单元测试（自动测试接入首批）。
/// 全部用临时目录注入，不碰真实数据；测试目标不进 Release IPA。
@MainActor
final class ReadingTests: XCTestCase {
    private var tempDir: URL!
    private var stats: ReadingStats!
    private var store: LibraryStore!
    private var annotations: AnnotationStore!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("judu-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir,
                                                withIntermediateDirectories: true)
        stats = ReadingStats(fileURL: tempDir.appendingPathComponent("stats.json"))
        store = LibraryStore(documentsURL: tempDir, stats: stats)
        annotations = AnnotationStore(folderURL: tempDir.appendingPathComponent("Annotations"))
    }

    override func tearDown() async throws {
        store = nil; stats = nil; annotations = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// 在临时 Documents 下造一本书：Books/<id>/extracted/<章节 xhtml>
    private func makeBook(chapters: [String], spineIndex: Int = 0,
                          page: Int = 0, pageCount: Int = 1,
                          lastReadAt: Date? = Date()) throws -> Book {
        let id = UUID()
        let extracted = tempDir.appendingPathComponent("Books/\(id.uuidString)/extracted")
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        var spine: [String] = []
        for (index, body) in chapters.enumerated() {
            let name = "chapter-\(index).xhtml"
            try "<html><head><title>题</title><style>.x{}</style></head><body>\(body)</body></html>"
                .write(to: extracted.appendingPathComponent(name),
                       atomically: true, encoding: .utf8)
            spine.append(name)
        }
        return Book(id: id, title: "测试书", author: "作者",
                    folder: "Books/\(id.uuidString)", coverPath: nil,
                    spine: spine, toc: [], addedAt: Date(),
                    spineIndex: spineIndex, page: page, pageCount: pageCount,
                    lastReadAt: lastReadAt)
    }

    private func noon(daysAgo: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!
        return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
    }

    // MARK: - 阅读字数：章节累计

    func testWordCountChapterAccumulation() throws {
        // 第1章 10 字，第2章 20 字，第3章 30 字
        let bodies = [String(repeating: "甲", count: 10),
                      String(repeating: "乙", count: 20),
                      String(repeating: "丙", count: 30)]
        // 未打开：0
        var book = try makeBook(chapters: bodies, lastReadAt: nil)
        XCTAssertEqual(WordCount.totalWords(for: [book], documentsURL: tempDir), 0)
        // 停在第2章一半：第1章全 + 第2章一半 = 10 + 10
        book.lastReadAt = Date(); book.spineIndex = 1; book.page = 1; book.pageCount = 2
        XCTAssertEqual(WordCount.totalWords(for: [book], documentsURL: tempDir), 20)
        // 读完（末章末页）：全书 60
        book.spineIndex = 2; book.page = 1; book.pageCount = 2
        XCTAssertEqual(WordCount.totalWords(for: [book], documentsURL: tempDir), 60)
    }

    func testWordCountIgnoresHeadStyleAndPunctuation() throws {
        // 正文「你好，世界 hello」= 4 中文字 + 1 英文词；head/style 不计
        let book = try makeBook(chapters: ["<p>你好，世界 hello</p>"],
                                spineIndex: 0, page: 1, pageCount: 2)
        XCTAssertEqual(WordCount.totalWords(for: [book], documentsURL: tempDir), 5)
    }

    // MARK: - 删记录后字数/书籍归零（1.5.1 修复防复发）

    func testDeleteRecordZeroesWordsAndBookCount() throws {
        let book = try makeBook(chapters: [String(repeating: "字", count: 100)],
                                spineIndex: 0, page: 1, pageCount: 2)
        let key = book.id.uuidString
        stats.add(bookKey: key, title: book.title,
                  from: noon(daysAgo: 0), to: noon(daysAgo: 0).addingTimeInterval(600))
        stats.save()
        XCTAssertEqual(stats.recordedBookKeys, [key])
        // 统计页口径：只算有记录的书
        let counted = [book].filter { stats.recordedBookKeys.contains($0.id.uuidString) }
        XCTAssertEqual(WordCount.totalWords(for: counted, documentsURL: tempDir), 100)

        stats.deleteBookRecord(key)
        XCTAssertTrue(stats.recordedBookKeys.isEmpty)
        XCTAssertEqual(stats.totalSeconds, 0)
        let after = [book].filter { stats.recordedBookKeys.contains($0.id.uuidString) }
        XCTAssertEqual(after.count, 0)
        XCTAssertEqual(WordCount.totalWords(for: after, documentsURL: tempDir), 0)
    }

    // MARK: - 私密书不记统计（1.5.2 防复发）

    func testPrivateBookExcludedFromStats() throws {
        let book = try makeBook(chapters: ["正文"])
        store.seedForUITest(book)
        let key = book.id.uuidString
        stats.add(bookKey: key, title: book.title,
                  from: noon(daysAgo: 0), to: noon(daysAgo: 0).addingTimeInterval(300))
        stats.save()
        XCTAssertEqual(stats.totalSeconds, 300)

        // 加入私密书架：旧记录删掉，计时层判定为私密
        store.setPrivate(bookID: book.id, isPrivate: true)
        XCTAssertEqual(stats.totalSeconds, 0)
        XCTAssertTrue(PrivateBooks.contains(key))

        // 移出后恢复普通判定
        store.setPrivate(bookID: book.id, isPrivate: false)
        XCTAssertFalse(PrivateBooks.contains(key))
    }

    // MARK: - TXT 分章 + GBK

    func testTXTImportChaptersGBK() throws {
        let text = """
        前言部分内容
        第1章 开始
        第一章正文甲
        第2章 继续
        第二章正文乙
        """
        let encoding = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let txtURL = tempDir.appendingPathComponent("测试小说.txt")
        try text.data(using: encoding)!.write(to: txtURL)

        let book = try LibraryStore.doImportTXT(from: txtURL,
                                                documentsURL: tempDir, title: "测试小说")
        XCTAssertEqual(book.title, "测试小说")
        XCTAssertEqual(book.toc.map(\.title), ["开始", "第1章 开始", "第2章 继续"])
        XCTAssertEqual(book.spine.count, 3)
        // GBK 正文正确解码进章节文件
        let extracted = tempDir.appendingPathComponent(book.folder)
            .appendingPathComponent("extracted")
        let chapter2 = try String(contentsOf: extracted.appendingPathComponent(book.spine[2]),
                                  encoding: .utf8)
        XCTAssertTrue(chapter2.contains("第二章正文乙"))
        // OPF/nav 齐全（TXT 目录修复防复发）
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: extracted.appendingPathComponent("content.opf").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: extracted.appendingPathComponent("nav.xhtml").path))
    }

    // MARK: - 统计周期

    func testStatsPeriods() {
        let key = "book-a"
        // 今天 10 分钟、3 天前 20 分钟、40 天前 30 分钟
        for (daysAgo, minutes) in [(0, 10), (3, 20), (40, 30)] {
            let start = noon(daysAgo: daysAgo)
            stats.add(bookKey: key, title: "书A",
                      from: start, to: start.addingTimeInterval(Double(minutes * 60)))
        }
        stats.save()
        XCTAssertEqual(stats.totalSeconds, 3600)
        XCTAssertEqual(stats.total(in: stats.interval(.day)), 600)
        // 本周至少含今天；全部含三段
        XCTAssertGreaterThanOrEqual(stats.total(in: stats.interval(.week)), 600)
        XCTAssertEqual(stats.total(in: stats.interval(.all)), 3600)
        XCTAssertEqual(stats.readingDayCount, 3)
        XCTAssertEqual(stats.ranking(in: stats.interval(.all)).first?.seconds, 3600)
        // 跨午夜拆分：23:50 读 20 分钟，两天各 10 分钟
        let beforeMidnight = Calendar.current.date(
            bySettingHour: 23, minute: 50, second: 0, of: noon(daysAgo: 1))!
        stats.add(bookKey: "book-b", title: "书B",
                  from: beforeMidnight, to: beforeMidnight.addingTimeInterval(1200))
        stats.save()
        XCTAssertEqual(stats.seconds(for: "book-b"), 1200)
        let yesterday = stats.interval(.day, containing: noon(daysAgo: 1))
        XCTAssertEqual(stats.total(in: yesterday), 600)
    }

    // MARK: - 备份恢复往返

    func testBackupRestoreRoundTrip() throws {
        let book = try makeBook(chapters: ["正文"], spineIndex: 0, page: 3, pageCount: 10)
        store.seedForUITest(book)
        let key = book.id.uuidString
        stats.add(bookKey: key, title: book.title,
                  from: noon(daysAgo: 0), to: noon(daysAgo: 0).addingTimeInterval(900))
        stats.save()
        let anchor = TextAnchor(js: ["startPath": [0], "startOffset": 0,
                                     "endPath": [0], "endOffset": 2,
                                     "quote": "正文", "prefix": "", "suffix": "",
                                     "textStart": 0])!
        annotations.add(Annotation(style: .yellow, thought: "想法",
                                   chapterPath: "chapter-0.xhtml", chapterTitle: "第一章",
                                   spineIndex: 0, anchor: anchor),
                        bookKey: key, title: book.title, author: book.author)

        let backup = BackupService.makeBackup(store: store, stats: stats,
                                              annotations: annotations)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let file = tempDir.appendingPathComponent("backup.json")
        try encoder.encode(backup).write(to: file)

        // 新环境恢复：进度/统计/笔记回来，重复恢复不翻倍
        let stats2 = ReadingStats(fileURL: tempDir.appendingPathComponent("stats2.json"))
        let store2 = LibraryStore(documentsURL: tempDir, stats: stats2)
        var fresh = book; fresh.page = 0; fresh.lastReadAt = nil
        store2.seedForUITest(fresh)
        let annotations2 = AnnotationStore(
            folderURL: tempDir.appendingPathComponent("Annotations2"))

        let message = try BackupService.restore(from: file, store: store2,
                                                stats: stats2, annotations: annotations2)
        XCTAssertTrue(message.contains("匹配 1 本书"))
        XCTAssertEqual(store2.books.first?.page, 3)
        XCTAssertEqual(stats2.totalSeconds, 900)
        XCTAssertEqual(annotations2.items(for: key).count, 1)
        XCTAssertEqual(annotations2.items(for: key).first?.thought, "想法")

        _ = try BackupService.restore(from: file, store: store2,
                                      stats: stats2, annotations: annotations2)
        XCTAssertEqual(stats2.totalSeconds, 900)
        XCTAssertEqual(annotations2.items(for: key).count, 1)
    }
}
