;;; gptel-memory.el --- make gptel remember things -*- lexical-binding: t; -*-
;;
;; Copyright (C) 2025 The TVL Contributors
;;
;; Author: Vincent Ambo <mail@tazj.in>
;; Version: 1.0
;; Package-Requires: (gptel)
;;
;;; Commentary:
;;
;; This package provides gptel tools which give LLMs the ability to store and
;; retrieve cross-session memory snippets. This is highly experimental, and it's
;; not yet clear how good LLMs are at actually making use of this memory.
;;
;; This requires Emacs with built-in SQLite support (all recent Emacsen in
;; nixpkgs have this).
(require 'gptel)

(unless (sqlite-available-p)
  (error "gptel-memory only works with compiled-in sqlite support"))

(defvar gptel-memory-db nil
  "SQLite database handle for gptel-memory.")

(defvar gptel-memory-file (expand-file-name "gptel-memory.sqlite" (xdg-data-home))
  "File path to gptel-memory database. In-memory only if `nil'.")

(defun gptel-memory--setup-db ()
  "Sets up the SQLite database schema if not already set up."
  (unless gptel-memory-db
    (setq gptel-memory-db (sqlite-open gptel-memory-file))
    (sqlite-execute gptel-memory-db "
CREATE TABLE IF NOT EXISTS memories (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    content TEXT NOT NULL,
    timestamp TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);")
    (sqlite-execute gptel-memory-db "
CREATE TABLE IF NOT EXISTS tags (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    tag_name TEXT NOT NULL UNIQUE
);")
    (sqlite-execute gptel-memory-db "
CREATE TABLE IF NOT EXISTS memory_tags (
    memory_id INTEGER NOT NULL,
    tag_id INTEGER NOT NULL,
    PRIMARY KEY (memory_id, tag_id),
    FOREIGN KEY (memory_id) REFERENCES memories(id) ON DELETE CASCADE,
    FOREIGN KEY (tag_id) REFERENCES tags(id) ON DELETE CASCADE
);")))

(defun gptel-memory--close-db ()
  "Closes the SQLite database connection."
  (when gptel-memory-db
    (sqlite-close gptel-memory-db)
    (setq gptel-memory-db nil)))

(defun gptel-memory-list-tags ()
  "Returns a list of all tags in the memory database as a formatted string."
  (unless gptel-memory-db (gptel-memory--setup-db))
  (let ((result (sqlite-select gptel-memory-db "SELECT tag_name FROM tags ORDER BY tag_name;")))
    (if result
        (concat "Available tags:\n"
                (mapconcat (lambda (row) (concat "- #" (car row))) result "\n"))
      "No tags found in memory database.")))

(defun gptel-memory-remember (text)
  "Store a memory with TEXT content. Extracts hashtags from TEXT.
Returns the ID of the newly created memory."
  (unless gptel-memory-db (gptel-memory--setup-db))

  ;; Extract hashtags from text (matches #word patterns)
  (let ((hashtags nil)
        (case-fold-search t))           ; Case-insensitive matching
    (with-temp-buffer
      (insert text)
      (goto-char (point-min))
      (while (re-search-forward "#\\([[:alnum:]_-]+\\)" nil t)
        (push (match-string 1) hashtags)))

    ;; Insert the memory and get its ID
    (sqlite-execute gptel-memory-db
                    "INSERT INTO memories (content) VALUES (?);"
                    (vector text))
    (let ((memory-id (caar (sqlite-select gptel-memory-db "SELECT last_insert_rowid();"))))

      ;; Process each hashtag
      (dolist (tag hashtags)
        ;; Try to insert tag or ignore if it already exists
        (sqlite-execute gptel-memory-db
                        "INSERT OR IGNORE INTO tags (tag_name) VALUES (?);"
                        (vector tag))

        ;; Get the tag ID (whether it was just created or already existed)
        (let ((tag-id (caar (sqlite-select gptel-memory-db
                                           "SELECT id FROM tags WHERE tag_name = ?;"
                                           (vector tag)))))

          ;; Link memory to tag
          (sqlite-execute gptel-memory-db
                          "INSERT INTO memory_tags (memory_id, tag_id) VALUES (?, ?);"
                          (vector memory-id tag-id))))

      (format "Memory stored successfully with ID %d. Tags: %s"
              memory-id
              (if hashtags
                  (mapconcat (lambda (tag) (concat "#" tag)) hashtags ", ")
                "none")))))

(defun gptel-memory-get-tag (tag)
  "Returns all memories associated with the given TAG as a string."
  (unless gptel-memory-db (gptel-memory--setup-db))

  (let* ((query "SELECT m.content FROM memories m
                 JOIN memory_tags mt ON m.id = mt.memory_id
                 JOIN tags t ON mt.tag_id = t.id
                 WHERE t.tag_name = ?
                 ORDER BY m.timestamp DESC;")
         (results (sqlite-select gptel-memory-db query (vector tag))))

    (if results
        (mapconcat (lambda (row) (format "- %s" (car row)))
                   results
                   "\n")
      (format "No memories found with tag: %s" tag))))

(defun gptel-memory-search (query &optional tags)
  "Search memories with a QUERY string and optional TAGS list.
QUERY is treated as a SQL LIKE pattern (use % for wildcards).
When TAGS is provided, search is limited to memories with those tags.
Returns a formatted string with the results."
  (unless gptel-memory-db (gptel-memory--setup-db))

  (let* ((base-query "SELECT DISTINCT m.content, m.timestamp FROM memories m")
         (where-clauses '())
         (params '())
         (final-query "")
         (results nil))

    ;; Build query conditionally based on parameters
    (when query
      (push "m.content LIKE ?" where-clauses)
      (push (format "%%%s%%" query) params))

    ;; Handle tag filtering if tags are provided
    (when (and tags (not (string-empty-p tags)))
      (let ((tag-list (split-string tags "," t "[ \t]+")))
        (setq base-query
              (concat base-query
                      " JOIN memory_tags mt ON m.id = mt.memory_id
                        JOIN tags t ON mt.tag_id = t.id"))
        (let ((tag-conditions (mapconcat (lambda (_) "t.tag_name = ?")
                                         tag-list " OR ")))
          (push (concat "(" tag-conditions ")") where-clauses)
          (setq params (append params tag-list)))))

    ;; Combine all parts into the final query
    (setq final-query
          (concat base-query
                  (when where-clauses
                    (concat " WHERE " (mapconcat #'identity where-clauses " AND ")))
                  " ORDER BY m.timestamp DESC"))

    ;; Execute query with parameters
    (setq results (sqlite-select gptel-memory-db final-query
                                 (vconcat (reverse params))))

    ;; Format results as a string
    (if results
        (concat "Found " (number-to-string (length results)) " memories:\n\n"
                (mapconcat
                 (lambda (row)
                   (let ((content (car row))
                         (timestamp (cadr row)))
                     (format "- [%s] %s"
                             (substring timestamp 0 16) ; Just date and time part
                             content)))
                 results
                 "\n"))
      "No memories found matching your search criteria.")))

(gptel-make-tool
 :name "remember"
 :function #'gptel-memory-remember
 :description "Store important information as a memory for future reference. Do not store memories about things that you know anyways."
 :args (list '(:name "text"
                     :type string
                     :description "The text content to remember. Include hashtags (e.g., #important) to categorize the memory. Use at least one tag."))
 :category "memory")

(gptel-make-tool
 :name "list_tags"
 :function #'gptel-memory-list-tags
 :description "Returns a list of all tags currently used in the memory database."
 :category "memory")

(gptel-make-tool
 :name "get_tag"
 :function #'gptel-memory-get-tag
 :description "Retrieves all memories associated with a specific tag."
 :args (list '(:name "tag"
                     :type string
                     :description "The tag name to search for (without the # symbol)."))
 :category "memory")

(gptel-make-tool
 :name "search_memory"
 :function #'gptel-memory-search
 :description "Search memories with a query string and optional tags filter. Only use this tool if you feel like context is needed, but not if you could answer the question or do the task without it."
 :args (list '(:name "query"
                     :type string
                     :description "Search term (uses SQL LIKE syntax, % for wildcards).")
             '(:name "tags"
                     :type string
                     :description "Optional comma-separated list of tags to filter by (e.g., 'work,important')."
                     :optional t))
 :category "memory")

(provide 'gptel-memory)
