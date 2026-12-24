# Results page (`results.html`)

The results and answers views are served from `app/public/results.html` and
`app/public/answers.html`, driven by `app/public/js/results.js` and
`app/public/js/answers.js`. Both load vendored Font Awesome; the answers page
also loads vendored marked 4.3.0 and highlight.js 11.7.0.

## Results page

Open `/results?id=<examId>` (the `/results` route serves `results.html`).
The layout contains:

- **Action buttons**: Dashboard, Current Exam, View Answers, Re-evaluate Exam,
  Terminate Session.
- **Score summary**: solved subtasks (`totalScore / totalPossibleScore`) and a
  rank badge (`High Score`, `Medium Score`, or `Low Score`).
- **Question cards**: each question's solved subtasks and verification items.
  Passing items show a check icon and failing items a times icon. For MCQ
  verifications the card also shows **Your answer**, **Correct answer**, and the
  explanation. When the facilitator returns a `domainBreakdown`, a **Domain
  Performance** card lists each domain's question count, score, percentage,
  and pass state against the 75% pass mark.

### Loading and polling

1. The page reads `id` from the query string and calls
   `GET /facilitator/api/v1/exams/<examId>/result`.
2. The facilitator wraps results as `{ success: true, data: ... }`; the page
   renders `data`.
3. A `404` triggers
   `GET /facilitator/api/v1/exams/<examId>/status`. If the exam is
   `EVALUATING`, the page polls status every 2 seconds (up to 100 seconds)
   until `EVALUATED`, then reloads the result. `EVALUATION_FAILED` shows an
   error. Other non-ready statuses stop with a status message.
4. Non-ready `404`/other errors or `401`/`403` show the error panel with
   **Retry**. For `401`/`403` the message explains that the exam belongs to
   another session or the session expired.

### Actions

- **Dashboard** navigates to `/`.
- **Current Exam** opens `/exam.html?id=<examId>` in a new tab.
- **View Answers** opens `/answers.html?id=<examId>` in a new tab.
- **Re-evaluate Exam** disables the button and sends
  `POST /facilitator/api/v1/exams/<examId>/evaluate` with no answer body. The
  facilitator reuses the persisted MCQ answers and starts grading again.
- **Terminate Session** opens the confirmation modal and sends
  `POST /facilitator/api/v1/exams/<examId>/terminate`. On success it returns
  to `/` and clears the lab environment. In multisession mode the facilitator
  clears the session cookie and tears down the per-session stack in the
  background.

## Answers page

Open `/answers.html?id=<examId>` from the results page. The page:

1. Fetches raw Markdown with `GET /facilitator/api/v1/exams/<examId>/answers`.
2. Renders it with marked (GitHub-flavored Markdown, line breaks enabled) and
   applies highlight.js to code blocks.
3. Shows **Back to Results**, which returns to `/results.html?id=<examId>`, or
   `/` if no ID is present.

Errors, including `401`/`403` ownership or session failures, show a retry
panel.
