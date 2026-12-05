--- Picker-local Alt mappings, also shown in the editor's shortcut guide.
return {
  {
    key = "<a-g>",
    action = "iara_glob",
    label = "Set the search path glob",
    detail = "Filter search paths by a glob such as *.lua."
      .. " Submit an empty glob to clear the filter.",
  },
  {
    key = "<a-h>",
    action = "iara_hidden",
    label = "Show or hide hidden paths",
    detail = "Toggle files and directories whose names begin with a dot.",
  },
  {
    key = "<a-i>",
    action = "iara_ignored",
    label = "Show or hide ignored paths",
    detail = "Toggle files and folders excluded by .gitignore or other"
      .. " ignore rules. Use Alt+H as well to include hidden paths.",
  },
  {
    key = "<a-r>",
    action = "iara_regex",
    label = "Toggle regular expressions",
    detail = "In Find in files, switch between literal text and regex.",
    scope = "Find in files",
  },
  {
    key = "<a-c>",
    action = "iara_case",
    label = "Cycle search case sensitivity",
    detail = "Cycle smart case, case-sensitive, and case-insensitive search."
      .. " Smart case matches case when the query contains uppercase letters.",
  },
  {
    key = "<a-s>",
    action = "iara_scope",
    label = "Cycle the search scope",
    detail = "Cycle between the project, the current file's folder,"
      .. " and the current file.",
  },
  {
    key = "<a-d>",
    action = "iara_dir",
    label = "Choose a search folder",
    detail = "Browse folders in the picker. Press Alt+D again"
      .. " to search in the current or typed folder.",
  },
  {
    key = "<a-x>",
    action = "iara_scope_root",
    label = "Search the whole project",
    detail = "Clear the current file or folder restriction.",
  },
}
