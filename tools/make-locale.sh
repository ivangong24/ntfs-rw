#!/bin/sh
# Turn a message catalogue (share/locale/<language>.txt) into the sed script
# that `ntfsrw` runs its messages through.
#
#   tools/make-locale.sh share/locale/zh-Hans.txt > zh-Hans.sed
#
# The catalogue is pairs of lines:
#   = The English message, with $1 $2 … where a name or number goes
#   > The same in the other language, with $1 $2 … wherever they belong
# Blank lines and lines starting with # are skipped. $1 … $7 must appear in the
# English line in that order. A message is matched as a whole (or as a whole
# tab-separated field), so put the longer of two similar messages first.

set -eu
[ $# -eq 1 ] && [ -f "$1" ] || { echo "usage: make-locale.sh <catalogue.txt>" >&2; exit 64; }
TAB=$(printf '\t')
en=""; have=0; n=0
while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in
        ""|"#"*) ;;
        "= "*)
            [ $have -eq 0 ] || { echo "$1:$n: the message before this one has no translation" >&2; exit 1; }
            en=${line#= }; have=1 ;;
        "> "*)
            [ $have -eq 1 ] || { echo "$1:$n: a translation without a message" >&2; exit 1; }
            # the message, literally, with each $N standing for "anything"
            pat=$(printf '%s' "$en" | sed -e 's/[][\.*^$(){}?+|/]/\\&/g' -e 's/\\\$[1-7]/(.*)/g')
            holes=$(printf '%s' "$en" | grep -o '\$[1-7]' | wc -l | tr -d ' ')
            # group 1 is what stands before the message (nothing, or a tab), so $N is group N+1
            rep=$(printf '%s' "${line#> }" | sed -e 's/[\&/]/\\&/g' \
                -e 's/\$7/\\8/g' -e 's/\$6/\\7/g' -e 's/\$5/\\6/g' -e 's/\$4/\\5/g' \
                -e 's/\$3/\\4/g' -e 's/\$2/\\3/g' -e 's/\$1/\\2/g')
            printf 's/(^|%s)%s(%s|$)/\\1%s\\%s/\n' "$TAB" "$pat" "$TAB" "$rep" "$((holes + 2))"
            have=0 ;;
        *) echo "$1:$n: a line must start with '= ', '> ' or '#'" >&2; exit 1 ;;
    esac
done <"$1"
[ $have -eq 0 ] || { echo "$1: the last message has no translation" >&2; exit 1; }
