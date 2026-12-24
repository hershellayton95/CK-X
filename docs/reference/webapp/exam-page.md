# Exam page (`exam.html`)

The exam interface is served at `/exam` and `/exam.html` from
`app/public/exam.html`. The entry module is `app/public/js/exam.js`, with
focused helpers under `app/public/js/components/`.

## Assets

All assets are served locally:

- Bootstrap 5.3.2, xterm.js 5.3.0, xterm-addon-fit 0.8.0, and Socket.IO client
  4.7.2 under `/vendor/`;
- the JetBrains Mono font stylesheet under `/vendor/fonts/`;
- `/css/exam.css`, `/js/exam.js` (ES module), and `/js/panel-resizer.js`.

## Layout

- **Header**: title, countdown timer, and three dropdowns:
  - **Exam Interface**: **Resize Terminal** (resets the question panel to 30%),
    **Toggle Fullscreen**, **Switch to Terminal / Remote Desktop**, and
    **Help**.
  - **Exam Controls**: **End Exam** (evaluate and keep the environment for
    review) and **Terminate Session** (destroy the environment immediately).
  - **Exam Information**: external **Exam Instructions**, plus the Kubernetes
    documentation entry.
- **Question panel**: previous/next buttons, a question dropdown, and the
  rendered question. Hands-on questions show `ssh <machineHostname>`, the
  namespace, concepts, the task body, and **Flag for review** /
  **Satisfied with answer** buttons. MCQ questions show the domain, concepts,
  options A–F as radio buttons, and the same flag/next controls.
- **Resizable divider**: drag to resize; double-click or **Resize Terminal**
  resets. The question panel width is stored in `localStorage` under
  `examPanelWidth`.
- **Environment panel**: a noVNC iframe with reconnect and fullscreen buttons,
  or an xterm.js terminal with a fullscreen button.
- **Modals**: start/continue session, end-exam confirmation, terminate-session
  confirmation, exam-end/time-up modal, and an access-error path that returns
  to `/`.

## Documentation links

On load the page calls `GET /api/ui-config` on the webapp. The response is:

```json
{
  "offline": true,
  "docsUrl": "/docs-site/docs/home/",
  "onlineDocsUrl": "https://kubernetes.io/docs/home/"
}
```

- Online deployments (`offline: false`) keep the default **Kubernetes
  Documentation** link at `docsUrl` (upstream by default).
- Offline deployments label the primary link **Kubernetes Documentation
  (Offline)**, point it at the local snapshot, and reveal **Kubernetes
  Documentation (Online)** pointing at `onlineDocsUrl`.
- `CKX_DOCS_URL` overrides `docsUrl`; `CKX_ONLINE_DOCS_URL` overrides
  `onlineDocsUrl`.

## Session and question loading

1. On `DOMContentLoaded`, the page starts the documentation configuration and
   fetches the exam ID from `?id=` in the URL (missing IDs return to `/`).
2. `GET /facilitator/api/v1/exams/<examId>/status`:
   - `EVALUATED` or `EVALUATING` opens a completed-exam modal with **Connect to
     Session**. This enters review mode: the timer and **End Exam** are hidden,
     a **Review Mode** badge is shown, questions are read-only, and the desktop
     still connects.
3. For active exams it calls `GET /facilitator/api/v1/exams/current` and
   `GET /facilitator/api/v1/exams/<examId>/questions`. Questions arrive with
   `answer` and `explanation` stripped by the facilitator.
4. `examDurationInMinutes` initializes the timer. If `info.events.examStartTime`
   exists, remaining time is computed from the start time so a page refresh
   does not reset the countdown.
5. The start modal adapts to state:
   - **New exam**: clicking **Start Exam** counts down 3 seconds, then starts.
   - **In progress**: **Continue Session** restores remaining time.
   - **Completed**: **Continue to Session** opens the read-only environment
     review.
6. Playground labs (`labType === "playground"`) replace question navigation
   with sandbox connection instructions, hide the nav controls, use session
   wording, and terminate instead of grading when ended or when the timer
   expires.

## Starting and ending a session

- **Start**: requests fullscreen, acquires a screen wake lock when supported,
  connects the remote desktop, starts the timer, and records
  `examStartTime` with `POST /facilitator/api/v1/exams/<examId>/events`.
- **Timer notifications**: toasts appear at 30 and 10 minutes; at 0:00 the page
  evaluates the exam (or terminates a playground).
- **End Exam** (normal labs): records `examEndTime`, then sends
  `POST /facilitator/api/v1/exams/<examId>/evaluate` with
  `{ "answers": { "<questionId>": "<option letter>" } }` for selected MCQ
  answers (empty for script labs). On success the page redirects to
  `/results?id=<examId>`; the environment remains available for review.
  When time expires, the end modal offers **View Results** while evaluation
  runs.
- **End Session** (playground): records the end event, calls
  `POST /facilitator/api/v1/exams/<examId>/terminate`, stops the timer, and
  returns to `/`.
- **Terminate Session**: confirms, calls `/terminate`, clears the environment,
  and redirects to `/`.
- **Heartbeat**: while the tab is open, the page calls
  `GET /facilitator/api/v1/exams/current` every 5 minutes so a candidate
  working only in the desktop does not trigger idle session expiry.
- `401`/`403`/`404` from exam APIs alert and redirect to `/`.

## Remote desktop and terminal

- **Remote desktop**: `GET /api/session-info` returns the caller's VNC
  password and target metadata. The iframe loads
  `/vnc-proxy/?autoconnect=true&resize=scale&show_dot=true&reconnect=true&password=<password>`.
  Failed connections retry after 5 seconds; the reconnect button reloads the
  iframe.
- **Browser terminal**: **Switch to Terminal** reveals an xterm.js terminal and
  connects to Socket.IO namespace `/ssh` (polling transport, automatic
  reconnect). The webapp resolves the caller's SSH target from the session
  cookie and opens one SSH connection per browser socket. Switching to terminal
  once shows a note that real exams provide remote desktop only.
- **Clipboard**: clicking an inline-code element copies its text to the
  browser clipboard and to the remote desktop through
  `POST /facilitator/api/v1/remote-desktop/clipboard`.

## Cleanup

On `beforeunload`, the page stops the session heartbeat, releases the wake
lock, and stops the timer.
