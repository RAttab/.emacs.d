;;; -*- lexical-binding: t; -*-
;; Project file management

(require 'project)
(require 'seq)
(require 'subr-x)


;; -----------------------------------------------------------------------------
;; Config
;; -----------------------------------------------------------------------------

(defvar project-source-extensions
  '(;; C / C++ / Assembly / Shaders
    "c" "h" "cc" "hh" "cpp" "hpp" "cxx" "hxx" "tcc" "ino" "s" "S"
    "glsl" "vert" "frag" "comp" "geom"
    ;; Systems / Compiled
    "go" "rs" "zig" "scala"
    ;; Lisp / BEAM
    "el" "lisp" "lm" "erl" "hrl" "ex" "exs"
    ;; Scripting / Web / Query
    "sh" "bash" "ebuild" "py" "gd" "js" "ts" "jsx" "tsx" "sql" "jq" "gdb"
    ;; Config / Data / Docs
    "md" "org" "txt" "yml" "yaml" "sls" "json" "toml" "tf" "tfvars" "dot"
    "xml" "html" "css" "mk" "cmake")
  "Fallback file extensions opened by `sync-project-files' outside a VCS project.")


;; -----------------------------------------------------------------------------
;; Helpers
;; -----------------------------------------------------------------------------

(defun utils/project-source-regexp ()
  "Return a regexp matching filenames with an extension in `project-source-extensions'."
  (concat "\\." (regexp-opt project-source-extensions) "\\'"))

(defun utils/project-default-dir ()
  "Return the current project root if available, or nil."
  (when-let* ((proj (project-current)))
    (if (fboundp 'project-root)
        (project-root proj)
      (car (with-no-warnings (project-roots proj))))))

(defvar auto-revert-mode--suppress-set-explicitly)

(defun utils/project-visible-dir-p (dir)
  "Return non-nil if DIR's basename does not start with a dot."
  (not (string-prefix-p "." (file-name-nondirectory (directory-file-name dir)))))

(defun utils/project-list-files-fallback (dir)
  "Recursively list source files under DIR, skipping dot-directories."
  (directory-files-recursively dir
                               (utils/project-source-regexp)
                               nil
                               #'utils/project-visible-dir-p))

(defun utils/project-list-files (dir &optional proj)
  "Return project files under DIR.
Uses `project-files' when PROJ (or `(project-current nil dir)') is
non-nil, falling back to `utils/project-list-files-fallback' otherwise."
  (let* ((dir (expand-file-name dir))
         (proj (or proj (project-current nil dir)))
         (files (if proj (project-files proj (list dir)) (utils/project-list-files-fallback dir))))
    (seq-filter #'file-regular-p files)))

(defun utils/project-close-missing-buffers (dir)
  "Close unmodified buffers visiting files under DIR that no longer exist.
Returns the number of buffers closed."
  (let ((dir (expand-file-name dir))
        (remote (file-remote-p dir))
        (closed 0))
    (dolist (buf (buffer-list))
      (when-let* ((file (buffer-file-name buf)))
        (when (and (equal (file-remote-p file) remote)
                   (file-in-directory-p file dir)
                   (not (file-exists-p file)))
          (if (buffer-modified-p buf)
              (message "Modified file no longer exists (kept open): %s" file)
            (kill-buffer buf)
            (setq closed (1+ closed))))))
    closed))

(defun utils/project-refresh-vc-on-display (window)
  "Run `vc-refresh-state' in WINDOW's buffer, once.
Meant for the buffer-local `window-buffer-change-functions', so that the
VC state of a buffer is computed the first time it is displayed."
  (when (or (< emacs-major-version 31)
            (eq (window-buffer window) (current-buffer)))
    (with-current-buffer (window-buffer window)
      (remove-hook 'window-buffer-change-functions
                   #'utils/project-refresh-vc-on-display t)
      (vc-refresh-state))))

(defun utils/project-setup-buffer (buf auto-revert)
  "Stand in for the hooks skipped while opening BUF in the background.
The VC state is refreshed when BUF is first displayed, and
`auto-revert-mode' is enabled when AUTO-REVERT is non-nil."
  (with-current-buffer buf
    (add-hook 'window-buffer-change-functions
              #'utils/project-refresh-vc-on-display nil t)
    (when auto-revert
      (let ((auto-revert-mode--suppress-set-explicitly t))
        (auto-revert-mode 1)))))

(defun utils/project-magit-revert-p (tracked)
  "Return non-nil if `magit-auto-revert-mode' would revert TRACKED files.
TRACKED is non-nil when the files come from a VCS listing."
  (and tracked
       (bound-and-true-p magit-auto-revert-mode)
       (not global-auto-revert-mode)))

(defun utils/project-call-quietly (fn)
  "Call FN with per-file VCS and `magit-auto-revert-mode' hooks suppressed."
  (let ((find-file-hook
         (seq-difference find-file-hook
                         '(vc-refresh-state magit-auto-revert-mode-check-buffers)))
        (change-major-mode-hook
         (remq 'magit-auto-revert-mode-cmhh change-major-mode-hook))
        (after-change-major-mode-hook
         (seq-difference after-change-major-mode-hook
                         '(magit-auto-revert-mode-enable-in-buffer
                           magit-auto-revert-mode-enable-in-buffers
                           magit-auto-revert-mode-check-buffers))))
    (funcall fn)))

(defun utils/project-record-buffer (table buf &optional path)
  "Record BUF's file paths (and optional PATH) in TABLE."
  (when path (puthash path buf table))
  (when-let* ((file (buffer-file-name buf)))
    (puthash file buf table))
  (when-let* ((truename (buffer-local-value 'buffer-file-truename buf)))
    (puthash (expand-file-name truename) buf table)))

(defun utils/project-buffer-visited-p (table buf)
  "Return non-nil if BUF's file path or truename is already in TABLE."
  (or (when-let* ((file (buffer-file-name buf)))
        (gethash file table))
      (when-let* ((truename (buffer-local-value 'buffer-file-truename buf)))
        (gethash (expand-file-name truename) table))))

(defun utils/project-visited-files-table ()
  "Return a hash table mapping visited file paths (and truenames) to buffers."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (buf (buffer-list))
      (utils/project-record-buffer table buf))
    table))

(defun utils/project-open-file (path visited auto-revert)
  "Visit PATH if not already in VISITED, setting up its buffer.
Returns non-nil if a new buffer was opened."
  (let ((buf (find-file-noselect path)))
    (unless (utils/project-buffer-visited-p visited buf)
      (utils/project-setup-buffer buf auto-revert)
      (utils/project-record-buffer visited buf path)
      t)))

(defun utils/project-open-files (files tracked)
  "Open FILES in the background, skipping files already visited.
TRACKED is non-nil when FILES come from a VCS listing.  Returns the
number of newly opened files."
  (let* ((auto-revert (utils/project-magit-revert-p tracked))
         (visited (utils/project-visited-files-table))
         (to-open (seq-remove (lambda (path) (gethash path visited)) files))
         (total (length to-open))
         (opened 0))
    (when (> total 0)
      (let ((progress (make-progress-reporter "Syncing project files..." 0 total))
            (idx 0))
        (utils/project-call-quietly
         (lambda ()
           (dolist (path to-open)
             (setq idx (1+ idx))
             (when (utils/project-open-file path visited auto-revert)
               (setq opened (1+ opened)))
             (progress-reporter-update progress idx))))
        (progress-reporter-done progress)))
    opened))


;; -----------------------------------------------------------------------------
;; Interactive
;; -----------------------------------------------------------------------------

(defun sync-project-files (dir)
  "Open project files under DIR and close buffers for deleted files."
  (interactive
   (list (read-directory-name "Project directory: " (utils/project-default-dir))))
  (let* ((dir (expand-file-name dir))
         (closed (utils/project-close-missing-buffers dir))
         (proj (project-current nil dir))
         (files (utils/project-list-files dir proj))
         (opened (utils/project-open-files files proj)))
    (message "Opened %d files, closed %d missing files." opened closed)))

(global-set-key (kbd "C-x r") 'sync-project-files)
