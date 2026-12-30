# packaging/common/python-darwin.sh: the Python of the Mac package. It is read
# by build-python.sh, which says what these functions are given and must do. It
# only defines functions.

# build_python_darwin TARGET ARCHIVE OUT: will build OUT/python.
build_python_darwin() {
  not_yet "$1"
}
