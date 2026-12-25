import Foundation

/// Descrizione (JSON Schema) degli strumenti esposti dal server MCP di Sessione.
enum MCPTools {
    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = [],
                             readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": name == "delete_exam"],
        ]
    }

    private static let date: [String: Any] = ["type": "string", "description": "YYYY-MM-DD"]
    private static let courseId: [String: Any] = ["type": "string", "description": "Course id (ni, ds, ssa, crypto) or short name"]

    static let definitions: [[String: Any]] = [
        tool("get_overview",
             "Snapshot of the study plan: today's tasks, all exams (dates, active/confirmed, readiness now and projected at the exam day, status), days of the last week with undone tasks, availability for the next 14 days, weekly hours, focus points. Call this first.",
             readOnly: true),
        tool("get_plan", "Day-by-day plan (tasks with id, course, kind, minutes, done) for a date range.", [
            "from": date, "days": ["type": "integer", "description": "Number of days, default 14, max 90"],
            "detailed": ["type": "boolean", "description": "Include each task's detail text"],
        ], readOnly: true),
        tool("get_course_progress",
             "All topics (chapters) of a course with id, status (to study / in progress / studied), estimated minutes, memory retention, confidence, focus, next review; plus the course's exams and recent quizzes.",
             ["course_id": courseId], required: ["course_id"], readOnly: true),
        tool("get_topic_material",
             "Self-check questions with model answers from the user's study guide for one topic, plus where the topic is covered in the full notes (chapters/sections). Use it to answer content questions or to quiz the user.",
             ["topic_id": ["type": "string"], "max_questions": ["type": "integer"]], required: ["topic_id"], readOnly: true),
        tool("search_material",
             "Search the user's notes (topic titles, self-check questions and answers, English→Italian glossary) for keywords. Use English technical terms for best results.",
             ["query": ["type": "string"], "course_id": courseId, "limit": ["type": "integer"]], required: ["query"], readOnly: true),
        tool("get_quiz_history", "Recent quiz and readiness-test results.",
             ["course_id": courseId, "limit": ["type": "integer"]], readOnly: true),
        tool("update_exam",
             "Change an exam: date, title, whether it is active in the plan (only active exams get study time), whether the date is confirmed, target readiness (0-1), days of final review before it, passed/grade. The plan is recomputed.",
             [
                "exam_id": ["type": "string"], "date": date, "title": ["type": "string"],
                "active": ["type": "boolean"], "confirmed": ["type": "boolean"],
                "target": ["type": "number", "description": "0.5-0.99"],
                "final_review_days": ["type": "integer"], "done": ["type": "boolean", "description": "Exam passed/taken"],
                "grade": ["type": "string"],
             ], required: ["exam_id"]),
        tool("add_exam", "Add an exam session (appello) for a course. The plan is recomputed.", [
            "course_id": courseId, "date": date, "title": ["type": "string"],
            "active": ["type": "boolean", "description": "Default true"], "confirmed": ["type": "boolean", "description": "Default true"],
            "target": ["type": "number"], "final_review_days": ["type": "integer", "description": "Default 3"],
            "topic_ids": ["type": "array", "items": ["type": "string"], "description": "Syllabus subset (e.g. a midterm); omit for the whole course"],
        ], required: ["course_id", "date"]),
        tool("delete_exam", "Delete an exam. Prefer update_exam(active=false) to keep an alternative session.",
             ["exam_id": ["type": "string"]], required: ["exam_id"]),
        tool("set_exam_scope", "Set which topics an exam covers (e.g. a midterm). Omit topic_ids or pass [] for the whole course.",
             ["exam_id": ["type": "string"], "topic_ids": ["type": "array", "items": ["type": "string"]]], required: ["exam_id"]),
        tool("set_availability",
             "Set study minutes available on specific days (holidays, other commitments, extra time). Omit minutes to restore the normal weekly hours on those days.",
             [
                "dates": ["type": "array", "items": date], "from": date, "to": date,
                "minutes": ["type": "integer", "description": "0 = day off"],
                "note": ["type": "string", "description": "Reason shown in the plan"],
             ]),
        tool("set_weekly_hours", "Set the default study minutes for each weekday.",
             ["minutes_monday_to_sunday": ["type": "array", "items": ["type": "integer"], "minItems": 7, "maxItems": 7]],
             required: ["minutes_monday_to_sunday"]),
        tool("set_task_done",
             "Mark a planned task as done or not done (only when the user says they did it). For a review, grade 1-4 (1 forgot … 4 easy); for the last block of a chapter, confidence 1-5.",
             [
                "task_id": ["type": "string"], "done": ["type": "boolean", "description": "Default true"],
                "grade": ["type": "integer"], "confidence": ["type": "integer"],
             ], required: ["task_id"]),
        tool("bring_forward",
             "Bring study work from the next working day (usually tomorrow) forward to today, when the user has extra time today. That day gets the same amount of time less; if the work is not done today it goes back there by itself. Quizzes and exam simulations stay on their day. Give minutes (approximate) or task_ids of that day; omit both for everything. put_back_task_ids returns brought-forward tasks of today to their day.",
             [
                "minutes": ["type": "integer", "description": "About how much, at least 15"],
                "task_ids": ["type": "array", "items": ["type": "string"]],
                "put_back_task_ids": ["type": "array", "items": ["type": "string"]],
             ]),
        tool("update_topics",
             "Update topics: 'studied' (already studied before, with confidence 1-5 and days_ago), 'reset' (back to not studied), 'focus'/'unfocus' (more frequent reviews), 'exclude'/'include' (not yet taught / not in the syllabus).",
             [
                "topic_ids": ["type": "array", "items": ["type": "string"]],
                "action": ["type": "string", "enum": ["studied", "reset", "focus", "unfocus", "exclude", "include"]],
                "confidence": ["type": "integer", "description": "1 confused … 5 could teach it"],
                "days_ago": ["type": "integer", "description": "When it was studied, default 3"],
             ], required: ["topic_ids", "action"]),
        tool("set_topic_effort", "Override the estimated study/practice minutes of a topic (reset=true restores the estimate).",
             ["topic_id": ["type": "string"], "study_minutes": ["type": "integer"], "practice_minutes": ["type": "integer"], "reset": ["type": "boolean"]],
             required: ["topic_id"]),
        tool("add_focus_point", "Add a note of something to work on (shown on the Today screen until ticked).",
             ["course_id": courseId, "text": ["type": "string"]], required: ["course_id", "text"]),
        tool("replan",
             "Recompute the plan. regenerate_today=true also rebuilds today's tasks (keeping the ones already done), e.g. after the user changed today's plans.",
             ["regenerate_today": ["type": "boolean"]]),
    ]
}
