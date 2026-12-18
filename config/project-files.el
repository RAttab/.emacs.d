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

(defun utils/project-open-files (files)
  "Open FILES in the background without running `vc-refresh-state' per file.
Skips files already visited by an open buffer.  Returns the number of
newly opened files."
  (let ((find-file-hook (remq 'vc-refresh-state find-file-hook))
        (opened 0))
    (dolist (path files)
      (unless (get-file-buffer path)
        (find-file-noselect path)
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
         (opened (utils/project-open-files files)))
    (message "Opened %d files, closed %d missing files." opened closed)))

(global-set-key (kbd "C-x r") 'sync-project-files)
