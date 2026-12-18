;;; -*- lexical-binding: t; -*-
;; Project file management

(require 'project)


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
    (project-root proj)))

(defun utils/project-visible-dir-p (dir)
  "Return non-nil if DIR's basename does not start with a dot."
  (not (string-prefix-p "." (file-name-nondirectory dir))))

(defun utils/project-list-files-fallback (dir)
  "Recursively list source files under DIR, skipping dot-directories."
  (directory-files-recursively dir
                               (utils/project-source-regexp)
                               nil
                               #'utils/project-visible-dir-p))

(defun utils/project-list-files (dir)
  "Return project files under DIR.
Uses `project-files' when DIR is inside a VCS project, falling back to
`utils/project-list-files-fallback' otherwise."
  (let* ((dir (expand-file-name dir))
         (proj (project-current nil dir))
         (files (if proj (project-files proj (list dir)) (utils/project-list-files-fallback dir))))
    (seq-filter #'file-regular-p files)))

(defun utils/project-close-missing-buffers (dir)
  "Close unmodified buffers visiting files under DIR that no longer exist.
Returns the number of buffers closed."
  (let ((dir (expand-file-name dir))
        (closed 0))
    (dolist (buf (buffer-list))
      (when-let* ((file (buffer-file-name buf)))
        (when (and (file-in-directory-p file dir)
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
  (with-current-buffer (window-buffer window)
    (remove-hook 'window-buffer-change-functions
                 #'utils/project-refresh-vc-on-display t)
    (vc-refresh-state)))

(defun utils/project-find-file-quietly (path)
  "Visit PATH in the background and return its buffer.
Skips the hooks that spawn processes for every file: `vc-refresh-state'
and the tracked-file check of `magit-auto-revert-mode'."
  (let ((find-file-hook
         (seq-difference find-file-hook
                         '(vc-refresh-state magit-auto-revert-mode-check-buffers)))
        (after-change-major-mode-hook
         (remq 'magit-auto-revert-mode-enable-in-buffers after-change-major-mode-hook)))
    (find-file-noselect path)))

(defun utils/project-setup-buffer (buf auto-revert)
  "Stand in for the hooks skipped by `utils/project-find-file-quietly' in BUF.
The VC state is refreshed when BUF is first displayed, and
`auto-revert-mode' is enabled when AUTO-REVERT is non-nil."
  (with-current-buffer buf
    (add-hook 'window-buffer-change-functions
              #'utils/project-refresh-vc-on-display nil t)
    (when auto-revert
      (auto-revert-mode 1))))

(defun utils/project-magit-revert-p (tracked)
  "Return non-nil if `magit-auto-revert-mode' would revert TRACKED files.
TRACKED is non-nil when the files come from a VCS listing."
  (and tracked
       (bound-and-true-p magit-auto-revert-mode)
       (not global-auto-revert-mode)))

(defun utils/project-open-files (files tracked)
  "Open FILES in the background, skipping files already visited.
TRACKED is non-nil when FILES come from a VCS listing.  Returns the
number of newly opened files."
  (let ((auto-revert (utils/project-magit-revert-p tracked))
        (opened 0))
    (dolist (path files)
      (unless (find-buffer-visiting path)
        (utils/project-setup-buffer (utils/project-find-file-quietly path) auto-revert)
        (setq opened (1+ opened))))
    opened))


;; -----------------------------------------------------------------------------
;; Interactive
;; -----------------------------------------------------------------------------

(defun sync-project-files (dir)
  "Open project files under DIR and close buffers for deleted files."
  (interactive
   (list (read-directory-name "Project directory: " (utils/project-default-dir))))
  (let* ((closed (utils/project-close-missing-buffers dir))
         (files (utils/project-list-files dir))
         (tracked (project-current nil (expand-file-name dir)))
         (opened (utils/project-open-files files tracked)))
    (message "Opened %d files, closed %d missing files." opened closed)))

(global-set-key (kbd "C-x r") 'sync-project-files)
