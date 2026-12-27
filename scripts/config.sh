# Sourced by the other scripts, from the repository's root.

# setting <name>: a value from Config/App.xcconfig, or Config/Local.xcconfig where that has it.
setting() {
  local files=(Config/App.xcconfig)
  [[ ! -f Config/Local.xcconfig ]] || files+=(Config/Local.xcconfig)
  awk -v name="$1" '$1 == name && $2 == "=" { value = $3 } END { print value }' "${files[@]}"
}
