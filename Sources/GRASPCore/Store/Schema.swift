import GRDB

/// The full database schema, applied via ordered, named migrations so the
/// schema can evolve safely as the app grows. Table/column names use
/// snake_case to match GRDB's default row-decoding convention.
enum Schema {
    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial") { db in
            try db.create(table: "semester") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("slug", .text).notNull().unique()
                t.column("sortKey", .integer).notNull()
                t.column("startsOn", .datetime)
                t.column("endsOn", .datetime)
            }

            try db.create(table: "course") { t in
                t.column("id", .text).primaryKey()
                t.column("semesterId", .text).references("semester", onDelete: .setNull)
                t.column("name", .text).notNull()
                t.column("code", .text)
                t.column("colorHex", .text)
                t.column("folderPath", .text)
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.column("isArchived", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "ix_course_folder", on: "course", columns: ["folderPath"], unique: true,
                condition: Column("folderPath") != nil
            )

            try db.create(table: "material") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).notNull().references("course", onDelete: .cascade)
                t.column("relativePath", .text).notNull()
                t.column("kind", .text).notNull()
                // markdown | pdf | docx | pptx | ipynb | image
                t.column("contentHash", .text)
                t.column("title", .text).notNull()
                t.column("noteDate", .datetime)
                t.column("topic", .text)
                t.column("chapter", .text)
                t.column("extractionState", .text).notNull()
                // pending | ok | skippedAsset | skippedEmpty | noTextLayer | unsupported | failed
                t.column("isStudyWorthy", .boolean).notNull().defaults(to: true)
                t.column("importedAt", .datetime)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(index: "ix_material_path", on: "material", columns: ["relativePath"], unique: true)
            try db.create(index: "ix_material_hash", on: "material", columns: ["contentHash"])
            try db.create(index: "ix_material_course", on: "material", columns: ["courseId"])

            try db.create(table: "materialLink") { t in
                t.column("materialId", .text).notNull().references("material", onDelete: .cascade)
                t.column("linkedMaterialId", .text).notNull().references("material", onDelete: .cascade)
                t.column("kind", .text).notNull() // sidecarOf | embeds
                t.primaryKey(["materialId", "linkedMaterialId", "kind"])
            }

            try db.create(table: "noteText") { t in
                t.column("materialId", .text).primaryKey().references("material", onDelete: .cascade)
                t.column("raw", .text).notNull()
                t.column("reflowed", .text).notNull()
                t.column("wordCount", .integer).notNull()
                t.column("hasMath", .boolean).notNull().defaults(to: false)
            }

            try db.create(virtualTable: "noteFTS", using: FTS5()) { t in
                t.synchronize(withTable: "noteText")
                t.column("reflowed")
                t.tokenizer = .porter(wrapping: .unicode61())
            }

            try db.create(table: "deck") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).notNull().references("course", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("chapter", .text)
                t.column("origin", .text).notNull() // auto | manual
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(index: "ix_deck_course", on: "deck", columns: ["courseId"])

            try db.create(table: "card") { t in
                t.column("id", .text).primaryKey()
                t.column("materialId", .text).references("material", onDelete: .setNull)
                t.column("front", .text).notNull()
                t.column("back", .text).notNull()
                t.column("hasMath", .boolean).notNull().defaults(to: false)
                t.column("imagePath", .text)
                t.column("sourceLine", .integer)
                t.column("origin", .text).notNull() // parser | ollama | manual | aiGenerated
                t.column("status", .text).notNull() // draft | active | suspended
                // FSRS scheduler state, inline: the due-queue query runs on
                // every card flip, so it must never require a join.
                t.column("due", .datetime).notNull()
                t.column("stability", .double).notNull().defaults(to: 0)
                t.column("difficulty", .double).notNull().defaults(to: 0)
                t.column("elapsedDays", .double).notNull().defaults(to: 0)
                t.column("scheduledDays", .double).notNull().defaults(to: 0)
                t.column("reps", .integer).notNull().defaults(to: 0)
                t.column("lapses", .integer).notNull().defaults(to: 0)
                t.column("schedulerState", .integer).notNull().defaults(to: 0)
                // 0 new, 1 learning, 2 review, 3 relearning
                t.column("lastReview", .datetime)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(
                index: "ix_card_due", on: "card", columns: ["due"],
                condition: Column("deletedAt") == nil && Column("status") == "active"
            )
            try db.create(index: "ix_card_material", on: "card", columns: ["materialId"])

            try db.create(table: "deckCard") { t in
                t.column("deckId", .text).notNull().references("deck", onDelete: .cascade)
                t.column("cardId", .text).notNull().references("card", onDelete: .cascade)
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.primaryKey(["deckId", "cardId"])
            }
            try db.create(index: "ix_deckcard_card", on: "deckCard", columns: ["cardId"])

            try db.create(table: "review") { t in
                t.column("id", .text).primaryKey()
                t.column("cardId", .text).notNull().references("card", onDelete: .cascade)
                t.column("reviewedAt", .datetime).notNull()
                t.column("grade", .integer).notNull() // 1 again .. 4 easy
                t.column("source", .text).notNull()   // flashcards | learn | test | cram | manual
                t.column("elapsedMS", .integer)
                t.column("dueBefore", .datetime)
                t.column("dueAfter", .datetime).notNull()
                t.column("stabilityAfter", .double)
                t.column("difficultyAfter", .double)
                t.column("schedulerVersion", .text).notNull()
            }
            try db.create(index: "ix_review_card", on: "review", columns: ["cardId", "reviewedAt"])
            try db.create(index: "ix_review_day", on: "review", columns: ["reviewedAt"])

            try db.create(table: "learnState") { t in
                t.column("cardId", .text).primaryKey().references("card", onDelete: .cascade)
                t.column("level", .integer).notNull().defaults(to: 0)
                t.column("consecutiveCorrect", .integer).notNull().defaults(to: 0)
                t.column("lastSeenAt", .datetime)
            }

            try db.create(table: "testAttempt") { t in
                t.column("id", .text).primaryKey()
                t.column("deckId", .text).references("deck", onDelete: .setNull)
                t.column("configJSON", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("scoreNumerator", .integer)
                t.column("scoreDenominator", .integer)
            }

            try db.create(table: "testItem") { t in
                t.column("id", .text).primaryKey()
                t.column("attemptId", .text).notNull().references("testAttempt", onDelete: .cascade)
                t.column("cardId", .text).references("card", onDelete: .setNull)
                t.column("ordinal", .integer).notNull()
                t.column("questionType", .text).notNull()
                t.column("promptText", .text).notNull()
                t.column("choicesJSON", .text)
                t.column("correctAnswer", .text)
                t.column("givenAnswer", .text)
                t.column("isCorrect", .boolean)
            }

            try db.create(table: "exam") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).notNull().references("course", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("examDate", .datetime).notNull()
            }

            try db.create(table: "importRun") { t in
                t.column("id", .text).primaryKey()
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("filesScanned", .integer)
                t.column("filesChanged", .integer)
                t.column("filesSkippedAsset", .integer)
                t.column("filesSkippedEmpty", .integer)
                t.column("cardsCreated", .integer)
                t.column("errorsJSON", .text)
            }
        }

        // A folder the scanner should never turn into a course, keyed by
        // its exact `Course.folderPath` string. Separate from `isArchived`
        // deliberately: archiving hides a course but still leaves its row
        // in place for `findOrCreateCourse` to find and reuse on rescan,
        // which is what makes it safe and reversible. This table is what
        // makes a *delete* safe too -- without an entry here, deleting a
        // vault-backed course's row just means the very next scan finds no
        // match and creates a brand new one.
        migrator.registerMigration("v2_excluded_folder") { db in
            try db.create(table: "excludedFolder") { t in
                t.column("folderPath", .text).primaryKey()
                t.column("excludedAt", .datetime).notNull()
            }
        }

        // Distinguishes an ephemeral, AI-generated test-only question
        // (cardId always nil by design) from a real card-backed testItem
        // whose card was later deleted (cardId set to nil by the existing
        // `onDelete: .setNull` FK) -- both look identical by cardId alone.
        migrator.registerMigration("v3_test_item_ai_generated") { db in
            try db.alter(table: "testItem") { t in
                t.add(column: "isAIGenerated", .boolean).notNull().defaults(to: false)
            }
        }

        // Backs the context-validation pipeline: `originalBack` preserves
        // the pre-refinement text so the review UI can show a diff and
        // offer a revert, `isContextRefined` flags which cards have one.
        migrator.registerMigration("v4_card_context_refinement") { db in
            try db.alter(table: "card") { t in
                t.add(column: "originalBack", .text)
                t.add(column: "isContextRefined", .boolean).notNull().defaults(to: false)
            }
        }

        // Widens the old exams-only table into the calendar's one table of
        // dated things (exams, quizzes, deadlines, study blocks). Built as
        // create-copy-drop rather than a rename plus `ALTER`s because two
        // of the changes SQLite can't do in place: `courseId` has to lose
        // its NOT NULL (a personal study block belongs to no course), and
        // the new `deckId` needs a real foreign key. Every existing exam
        // row carries over as `kind = 'exam'`, keeping whatever exam dates
        // are already set -- and the FSRS biasing they drive -- intact.
        migrator.registerMigration("v5_calendar_event") { db in
            try db.create(table: "calendarEvent") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).references("course", onDelete: .cascade)
                t.column("deckId", .text).references("deck", onDelete: .setNull)
                t.column("kind", .text).notNull().defaults(to: "exam")
                t.column("title", .text).notNull()
                t.column("startsAt", .datetime).notNull()
                t.column("endsAt", .datetime)
                t.column("isAllDay", .boolean).notNull().defaults(to: true)
                t.column("sourceEventId", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.execute(sql: """
                INSERT INTO calendarEvent
                    (id, courseId, deckId, kind, title, startsAt, endsAt, isAllDay,
                     sourceEventId, createdAt, updatedAt)
                SELECT id, courseId, NULL, 'exam', name, examDate, NULL, 1,
                       NULL, examDate, examDate
                FROM exam
                """)
            try db.drop(table: "exam")
            // Every calendar read is a date-range scan (a month grid, the
            // agenda's next N, Home's upcoming alerts), never a lookup by id.
            try db.create(index: "calendarEvent_on_startsAt", on: "calendarEvent", columns: ["startsAt"])
        }

        // Links a generated study block back to the exam it was planned
        // for. Without it, regenerating a plan (or deleting the exam)
        // would leave the old blocks stranded on the calendar with no way
        // to tell them apart from ones added by hand -- which must never
        // be swept up by a regenerate.
        migrator.registerMigration("v6_calendar_event_parent") { db in
            try db.alter(table: "calendarEvent") { t in
                t.add(column: "parentEventId", .text)
            }
        }

        // A generated study overview of one note -- takeaways, definitions,
        // an outline, formulas and one concept diagram. Keyed on the
        // material exactly the way `noteText` is, because the material is
        // the unit the model actually reads. A deck's overview is its
        // materials' overviews stitched at read time rather than a stored
        // thing of its own: a deck gains and loses materials as cards move
        // between decks, so a deck-owned overview would go stale on a
        // schedule nothing here tracks.
        //
        // The body is one JSON blob rather than a table per section. It is
        // always written whole, always read whole, and never queried by its
        // contents -- `noteFTS` already covers searching what a note said.
        // Five join tables and a tree reassembly to render one document
        // would buy a query nobody asks; `testItem.choicesJSON` already
        // sets this precedent.
        //
        // What stays out of the blob is everything read *without*
        // rendering. `sourceContentHash` is the staleness key, compared
        // against `material.contentHash`, so "which overviews need
        // rewriting" is a join rather than a decode of every row.
        // `bodySchemaVersion` makes a body written by an older shape of
        // `OverviewDocument` detectable and regenerable instead of
        // half-decoded. And `mermaidSource` is its own column because it is
        // the model's verbatim output: keeping it outside the blob is what
        // lets an improved `MermaidParser` re-read an existing diagram
        // without another round trip to a local model.
        migrator.registerMigration("v7_note_overview") { db in
            try db.create(table: "noteOverview") { t in
                t.column("materialId", .text).primaryKey()
                    .references("material", onDelete: .cascade)
                t.column("bodyJSON", .text).notNull()
                t.column("bodySchemaVersion", .integer).notNull().defaults(to: 1)
                t.column("mermaidSource", .text)
                // Nullable because `material.contentHash` is.
                t.column("sourceContentHash", .text)
                t.column("sourceWordCount", .integer).notNull().defaults(to: 0)
                // 1 for a note summarised in one pass, N for a long note
                // summarised section-wise -- see `OverviewChunker`.
                t.column("chunkCount", .integer).notNull().defaults(to: 1)
                t.column("generator", .text).notNull()
                t.column("model", .text)
                t.column("generatedAt", .datetime).notNull()
            }
            // Deliberately no index. Every read is either a primary-key
            // lookup by materialId or a join from material rows a deck has
            // already resolved, and staleness is decided against that same
            // joined row -- nothing ever scans this table on its own, so an
            // index would only cost writes.
        }

        // Sync between devices: a one-row `syncState` and a `syncOutbox`
        // that triggers fill as rows change -- see `SyncSchema`. Recording
        // is off until the profile signs in to an account, so a local-only
        // profile pays nothing but a trigger's WHEN check.
        migrator.registerMigration("v8_sync") { db in
            try SyncSchema.createTables(db)
        }

        // Exam study guides (see `StudyGuide`). A guide is its own row, not
        // a kind of deck or overview: it belongs to an exam rather than a
        // lecture, spans several decks, and carries what lecture notes don't
        // (question counts per part, skills, traps). The parsed document is
        // one JSON body like `noteOverview`'s; which decks each part covers,
        // and how sure the student is of each skill, are rows of their own
        // because the student edits them and they must sync one at a time.
        migrator.registerMigration("v9_study_guide") { db in
            try db.create(table: "studyGuide") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).notNull().indexed()
                    .references("course", onDelete: .cascade)
                t.column("examEventId", .text).indexed()
                    .references("calendarEvent", onDelete: .setNull)
                t.column("materialId", .text)
                    .references("material", onDelete: .setNull)
                t.column("title", .text).notNull()
                t.column("bodyJSON", .text).notNull()
                t.column("bodySchemaVersion", .integer).notNull().defaults(to: 1)
                t.column("sourceContentHash", .text)
                t.column("parser", .text).notNull().defaults(to: "rules")
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.execute(sql: """
                CREATE UNIQUE INDEX studyGuide_materialId ON studyGuide(materialId)
                WHERE materialId IS NOT NULL
                """)
            try db.create(table: "studyGuidePartDeck") { t in
                t.column("guideId", .text).notNull()
                    .references("studyGuide", onDelete: .cascade)
                t.column("partIndex", .integer).notNull()
                t.column("deckId", .text).notNull().indexed()
                    .references("deck", onDelete: .cascade)
                t.column("isManual", .boolean).notNull().defaults(to: false)
                t.primaryKey(["guideId", "partIndex", "deckId"])
            }
            try db.create(table: "skillRating") { t in
                t.column("guideId", .text).notNull()
                    .references("studyGuide", onDelete: .cascade)
                t.column("skillId", .text).notNull()
                t.column("rating", .text).notNull()
                t.column("ratedAt", .datetime).notNull()
                t.primaryKey(["guideId", "skillId"])
            }
            // The new tables sync like the rest; this re-creates every
            // table's triggers, which is idempotent for the old ones.
            try SyncSchema.installTriggers(db)
        }

        // Which synced tables this device has pulled from the start. A
        // device on an older build skips rows for tables it doesn't have
        // yet, and its pull cursor moves past them; without this, updating
        // it (the iPhone, after study guides) left those rows on the server
        // but never on the device. NULL: nothing recorded, so the next sync
        // pulls everything once. See `SyncEngine.pull`.
        migrator.registerMigration("v10_sync_pulled_tables") { db in
            try db.alter(table: "syncState") { t in
                t.add(column: "pulledTables", .text)
            }
        }

        // A lecture date the student sets by hand, for a deck whose date
        // couldn't be read from its notes (no date in the filename or
        // front matter). `deck` already syncs whole-row, so this column
        // just rides along -- no new sync table needed.
        migrator.registerMigration("v11_deck_manual_date") { db in
            try db.alter(table: "deck") { t in
                t.add(column: "manualLessonDate", .datetime)
            }
        }

        // A manual date range, for a deck covering several lectures on one
        // topic (e.g. a Microeconomics unit spanning two class days).
        migrator.registerMigration("v12_deck_manual_date_range") { db in
            try db.alter(table: "deck") { t in
                t.add(column: "manualLessonDateEnd", .datetime)
            }
        }

        // A saved bank of AI-written code questions, checked by running them
        // (see `CodeQuestionBuilder`), and the payload a test keeps for each
        // one it asked. `testQuestion` syncs like the rest.
        migrator.registerMigration("v13_test_question") { db in
            try db.create(table: "testQuestion") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).notNull().indexed()
                    .references("course", onDelete: .cascade)
                t.column("deckId", .text).notNull().indexed()
                    .references("deck", onDelete: .cascade)
                t.column("materialId", .text)
                    .references("material", onDelete: .setNull)
                t.column("kind", .text).notNull()
                t.column("language", .text).notNull()
                t.column("bodyJSON", .text).notNull()
                t.column("sourceContentHash", .text)
                t.column("verifiedBy", .text).notNull()
                t.column("model", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.alter(table: "testItem") { t in
                t.add(column: "payloadJSON", .text)
            }
            try SyncSchema.installTriggers(db)
        }

        // Test history and weak-spot lookups read `testItem` by card and by
        // attempt; neither had an index.
        migrator.registerMigration("v14_test_item_indexes") { db in
            try db.create(index: "ix_testitem_attempt", on: "testItem", columns: ["attemptId"])
            try db.create(index: "ix_testitem_card", on: "testItem", columns: ["cardId"])
        }

        // A short explanation of a study-guide skill, written on request and
        // kept so it isn't paid for twice. Local to this device (not synced):
        // it can always be written again.
        migrator.registerMigration("v15_skill_explanation") { db in
            try db.create(table: "skillExplanation") { t in
                t.column("guideId", .text).notNull()
                t.column("skillId", .text).notNull()
                t.column("body", .text).notNull()
                t.column("model", .text)
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["guideId", "skillId"])
            }
        }

        // A study-guide part's notes rewritten as readable blocks, kept per
        // device so it isn't written twice (it can always be written again).
        migrator.registerMigration("v16_part_rewrite") { db in
            try db.create(table: "partRewrite") { t in
                t.column("guideId", .text).notNull()
                t.column("partIndex", .integer).notNull()
                t.column("bodyJSON", .text).notNull()
                t.column("model", .text)
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["guideId", "partIndex"])
            }
        }

        // Questions the AI wrote from a study guide's parts. No longer
        // written (guide tests use the guide's own worked examples); kept so
        // the migration history stays intact.
        migrator.registerMigration("v17_guide_question") { db in
            try db.create(table: "guideQuestion") { t in
                t.column("id", .text).primaryKey()
                t.column("guideId", .text).notNull().indexed()
                t.column("partIndex", .integer).notNull()
                t.column("prompt", .text).notNull()
                t.column("answer", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v18_learn_streak") { db in
            try db.create(table: "learnStreak") { t in
                t.column("id", .text).primaryKey()
                t.column("count", .integer).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try SyncSchema.installTriggers(db)
        }

        // Questions as their own feature. Additive only: every column is
        // nullable or defaulted, so all existing rows keep working (source
        // "ai", status "active"). `cardId` is a soft link with no foreign key,
        // so a pulled question can never fail on a card this device lacks.
        // `imageId` is for photo import (Stage 3) and has no table yet.
        migrator.registerMigration("v19_questions") { db in
            try db.alter(table: "testQuestion") { t in
                t.add(column: "source", .text).notNull().defaults(to: "ai")
                t.add(column: "status", .text).notNull().defaults(to: "active")
                t.add(column: "cardId", .text)
                t.add(column: "imageId", .text)
            }
            try db.alter(table: "testItem") { t in
                t.add(column: "questionId", .text)
            }
            try db.create(index: "ix_testitem_question", on: "testItem", columns: ["questionId"])
            try SyncSchema.installTriggers(db)
        }

        // Photo import (Stage 3): the picture a question was read from, as a
        // compressed JPEG kept in the row so it syncs like any other row. It
        // stays on the device while its question is a draft (`status` draft),
        // exactly like the question, and syncs once the question is approved.
        // The question's `imageId` points at it; the link has no foreign key,
        // so a question that arrives before its picture never fails.
        migrator.registerMigration("v20_question_images") { db in
            try db.create(table: "questionImage") { t in
                t.column("id", .text).primaryKey()
                t.column("courseId", .text).references("course", onDelete: .cascade)
                t.column("jpegBase64", .text).notNull()
                t.column("width", .integer).notNull()
                t.column("height", .integer).notNull()
                t.column("status", .text).notNull().defaults(to: "draft")
                t.column("createdAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            // Where on the picture the question is ("x,y,width,height", fractions of
            // the page from its top left corner), so a thumbnail can show just that part.
            try db.alter(table: "testQuestion") { t in
                t.add(column: "imageCrop", .text)
            }
            // Pictures are pulled apart from the other rows, in small pages, with their own
            // cursor, so a picture that fails to arrive never holds back cards or reviews.
            try db.alter(table: "syncState") { t in
                t.add(column: "pictureCursor", .text)
            }
            try SyncSchema.installTriggers(db)
        }

        // A note the student added to a deck by hand, even when it gave no
        // cards, so the deck's overview still counts it. Kept on this device
        // only (it is not in `SyncSchema`), like which course folder a
        // vault import came from.
        migrator.registerMigration("v21_deck_material") { db in
            try db.create(table: "deckMaterial") { t in
                t.column("deckId", .text).notNull().references("deck", onDelete: .cascade)
                t.column("materialId", .text).notNull().references("material", onDelete: .cascade)
                t.column("addedAt", .datetime).notNull()
                t.primaryKey(["deckId", "materialId"])
            }
            try db.create(index: "ix_deckmaterial_material", on: "deckMaterial", columns: ["materialId"])
        }

        return migrator
    }

    /// Migrates, first dropping rows whose parent is gone. A migration is
    /// followed by a foreign-key check of the whole database, so one orphan
    /// -- say a skill rating synced in for a study guide this device never
    /// had -- would otherwise make every pending migration fail and leave
    /// the library unopenable.
    static func migrateRemovingOrphans(_ queue: DatabaseQueue) throws {
        let migrator = migrator()
        if try queue.read({ try migrator.hasCompletedMigrations($0) }) == false {
            try queue.write { db in
                for violation in try Row.fetchAll(db, sql: "PRAGMA foreign_key_check") {
                    let table: String = violation["table"]
                    if let rowid: Int64 = violation["rowid"] {
                        try db.execute(sql: "DELETE FROM \"\(table)\" WHERE rowid = ?", arguments: [rowid])
                    }
                }
            }
        }
        try migrator.migrate(queue)
    }
}
