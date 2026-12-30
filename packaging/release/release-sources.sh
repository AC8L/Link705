# Sourced by keep-sources.sh and release-files.sh, never run: which files are
# the source of a kind of package, so that what the one keeps is what the other
# asks for. The caller has root, the repository's folder, and die.

# source_list KIND: one a line, what packaging/KIND/source-names names, then
# sources.conf and every build*.sh but the tests. A line with a / in it is the
# path of a file in the repository, any other the name of an archive in
# sources.conf. Run it as list=$(source_list KIND) || exit 1.
source_list() {
  local dir=$root/packaging/$1 name file
  [ -s "$dir/source-names" ] || die "packaging/$1/source-names is missing or empty"
  while IFS= read -r name || [ -n "$name" ]; do
    case "/$name/" in
      //*|*/../*) die "packaging/$1/source-names: '$name' is no name and no path in this repository" ;;
    esac
    printf '%s\n' "$name"
  done < "$dir/source-names"
  echo "packaging/$1/sources.conf"
  for file in "$dir"/build*.sh; do
    case "$file" in *_test.sh) ;; *) echo "packaging/$1/${file##*/}" ;; esac
  done
}

# source_files KIND: the name of each of these files without its folder. An
# archive's is the last part of its URL, as fetch-source.sh keeps it. Nothing
# is downloaded.
source_files() {
  local list name file
  list=$(source_list "$1") || exit 1
  while IFS= read -r name; do
    case "$name" in
      */*) file=${name##*/} ;;
      *) file=$(awk -v name="$name" '$1 == name { n = split($3, part, "/"); print part[n]; exit }' \
           "$root/packaging/common/sources.conf" "$root/packaging/$1/sources.conf") && [ -n "$file" ] ||
           die "packaging/$1/source-names: there is no archive for '$name'" ;;
    esac
    printf '%s\n' "$file"
  done <<< "$list"
}
