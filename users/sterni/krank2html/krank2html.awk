#!/usr/bin/env -S gawk -f
# SPDX-FileCopyrightText: Copyright © 2025 sterni <sternenseemann@systemli.org>
# SPDX-License-Identifier: MIT
#
# See krank2html(1) or man -l ./krank2html.1 for details.

function esc(str,    tmp)
{
  tmp = str
  gsub(/</, "\\&lt;", tmp)
  gsub(/>/, "\\&gt;", tmp)
  gsub(/&/, "\\&amp;", tmp)
  gsub(/"/, "\\&quot;", tmp)
  gsub(/'/, "\\&#039;", tmp)

  return tmp
}

BEGIN {
  i = 0
  link_format = "#"

  if("KRANK2HTML_LINK_FORMAT" in ENVIRON) {
    # needs to be a replacement text for gensub(), e.g.
    # "https://github.com/nixos/nixpkgs/blob/master/\\1#L\\2"
    link_format = ENVIRON["KRANK2HTML_LINK_FORMAT"]
  }

  print "<ul>"
}
$0 ~ /^./ { portion[i] = $0; i += 1; }
$0 ~ /^$/ {
  if(i > 0) {

    if(portion[1] ~ /^\s+IssueTracker/ && portion[0] !~ /info:$/) {
      if(portion[2] ~ /^\s+Error/) {
        for(line in portion) {
          print portion[line] > "/dev/stderr"
        }
        print > "/dev/stderr"
      } else {
        loc_regex = "^([^:]+):([0-9]+):[0-9]+: [a-z]+:$"
        loc_link = gensub(loc_regex, link_format, "g", portion[0])
        loc_display = gensub(loc_regex, "\\1:\\2", "g", portion[0])

        issue_link = esc(gensub(/^\s+IssueTracker check for (.*)/, "\\1",
                         "g", portion[1]))
        issue_title = esc(gensub(/^\s+\| title: (.*)$/, "\\1", "g", portion[3]))

        issue_status = esc(gensub(/^\s+the issue is ([a-zA-Z]+ [a-zA-Z]+).*/,
                                  "\\1", "g", portion[2]))

        printf "<li><a href=\"%s\">%s</a>: Issue <a href=\"%s\">%s</a> is %s</li>\n",
          loc_link, loc_display, issue_link, issue_title, issue_status
      }
    }

    delete portion;
    i = 0
  }
}

END { print "</ul>" }
