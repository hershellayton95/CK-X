# Dashboard (`index.html`)

The landing page at `/` is served from `app/public/index.html` and driven by
`app/public/js/index.js`. It loads the lab registry, starts or resumes the
caller's lab, and shows the provisioning progress.

## Assets

All browser dependencies are vendored under `/vendor/` and loaded locally:
Bootstrap 5.3.2 CSS/JS and Font Awesome 6.4.0 CSS. Page styles live in
`/css/index.css`. There are no CDN requests.

## Layout

- **Navbar**: brand link and a **View Result** item that is hidden until the
  current exam is `EVALUATING` or `EVALUATED`.
- **Hero**: primary **START EXAM** button.
- **Features**: six static feature cards.
- **Loading overlay**: shown while a lab is provisioning; it contains a
  progress bar, a status message, the selected lab name, and elapsed-time
  hints.
- **Exam selection modal**: category selector, lab selector, and description
  panel showing the lab description, difficulty, and exam duration. The
  category list is extended from the returned labs, so categories such as
  `Playground` appear without editing the HTML.
- **Active session modal**: created dynamically when the browser already owns a
  lab. It offers **RESUME SESSION** or **TERMINATE SESSION**.

## Flow

1. On load, the page calls `GET /facilitator/api/v1/exams/current` and
   `GET /facilitator/api/v1/assessments/` (the canonical facilitator route is
   `/api/v1/assessments`; `/api/v1/assements` is a legacy alias).
2. If the current exam is `CREATED`, `PROVISIONING`, or `PREPARING`, the page
   shows the loading overlay and resumes watching its status. On `READY` it
   redirects to `/exam.html?id=<examId>`. A `PREPARATION_FAILED` or
   `CLEANUP_FAILED` status clears the stale local pointers.
3. If the current exam is `READY`, the page redirects directly to the exam.
   If it is `EVALUATING` or `EVALUATED`, the navbar exposes **View Result**,
   which opens `/results?id=<examId>`.
4. Clicking **START EXAM** checks `/exams/current` again. With an active exam it
   opens the resume/terminate modal; otherwise it opens the selection modal.
5. Starting a selected lab sends `POST /facilitator/api/v1/exams/` with the
   selected lab entry from `labs.json`.
   - `429` means all lab slots are in use; the message and `Retry-After` value
     are shown.
   - `409` with `currentExamId` resumes the caller's existing lab.
   - Success stores `currentExamId` in `localStorage`, watches status, and
     redirects to `/exam.html?id=<examId>` once `READY`.

## Provisioning progress

Status watches prefer Server-Sent Events on
`GET /facilitator/api/v1/exams/<examId>/events`. If `EventSource` is
unavailable or the stream fails, the page falls back to polling
`GET /facilitator/api/v1/exams/<examId>/status` once per second.

Status responses include `status`, `phase` (`containers`, `cluster`, or
`ready`), `warmUpTimeInSeconds`, and `message`. The overlay:

- estimates container progress up to 30% while `phase` is `containers`;
- estimates cluster/setup progress up to 95% while `phase` is `cluster`,
  using `warmUpTimeInSeconds` as the expected duration;
- jumps to 100% when status becomes `READY`.

Provisioning failures show a failure message and stop watching. Network errors
during polling retry until the lab reaches a terminal status.

## Local browser state

`localStorage` holds UI conveniences only:

- `currentExamId`: most recently created exam ID;
- `currentExamData`: last `/exams/current` response, used by **View Result**.

Server-side authorization is independent of this state: in multisession mode
the facilitator identifies the caller by the signed `ckx_session` cookie and
rejects foreign or expired exams with `401`/`403`/`404`.

## Errors

Labs-list and lab-start failures are reported with browser alerts. An expired
or foreign session reported by the exam APIs redirects back to `/` from the
exam and results pages.
