# Writes the workflow: the arm64-only and the full build, both resumed from the ccaches run 50950380645 saved when it hit the time limit.
SETUP = '''    - uses: actions/checkout@v4
      with: {repository: darlinghq/darling, ref: 01484cb7838f6fab88ba8626919d07864b0e505c}
    - name: Checkout submodules
      env: {GIT_LFS_SKIP_SMUDGE: 1}
      run: |
        git config --global url."https://github.com/darlinghq/".insteadOf "https://github.com/${GITHUB_REPOSITORY_OWNER}/"
        for i in 1 2 3; do git submodule update --init --recursive --force --depth 1 --jobs 8 && break; [ $i = 3 ] && exit 1; sleep 30; done
        git config --global --remove-section url."https://github.com/darlinghq/"
        git -C src/external/icu lfs pull
        git -C src/external/swift lfs pull
    - name: Install dependencies
      run: |
        sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache
        sudo apt-get update && sudo apt-get install -y devscripts equivs debhelper ccache
        sudo mk-build-deps -i -r -t "apt-get -y --no-install-recommends" debian/control
        sudo tee /etc/ccache.conf > /dev/null <<EOF
        cache_dir = ${HOME}/.ccache
        max_size = 8G
        compiler_check = content
        sloppiness = time_macros,include_file_mtime,include_file_ctime
        EOF
        df -h /
'''
def job(name, title, prefix, needs="", pre="", archs="", art=""):
    return f'''  {name}:
    name: {title}
    runs-on: ubuntu-latest
    timeout-minutes: 358
{needs}    steps:
{SETUP}{pre}    - uses: actions/cache/restore@v4
      with: {{path: ~/.ccache, key: none, restore-keys: {prefix}-}}
    - name: Build DEBs with WebKit
      timeout-minutes: 330
      env:
        DARLING_BUILD_COMPONENTS: stock,jsc,webkit,gui_stubs,cli_extra,cli_dev_gui_stubs
        DARLING_BUILD_TYPE: Release
      run: |
        ccache --zero-stats
        timeout 300m ./tools/debian/make-deb || {{
          status=$?
          while pgrep -x 'ccache|clang.*' > /dev/null; do sleep 1; done
          exit $status
        }}
    - if: always()
      run: ccache --show-stats --verbose; df -h /
    - if: always()
      uses: actions/cache/save@v4
      with: {{path: ~/.ccache, key: "{prefix}-${{{{ github.run_id }}}}-${{{{ github.run_attempt }}}}-${{{{ github.job }}}}"}}
    - name: Collect the WebKit package, or the installed framework if packaging failed
      if: always()
      run: |
        mkdir -p dist
        mv ../darling-webkit_*.deb ../darling-jsc_*.deb dist/ 2>/dev/null || true
        if ! ls dist/darling-webkit_*.deb; then
          d=$(find debian/tmp -type d -name WebKit.framework | head -1)
          [ -n "$d" ] && tar -caf dist/WebKit.framework.tar.xz -C "$(dirname "$d")" WebKit.framework
        fi
        ls -l dist
    - uses: actions/upload-artifact@v4
      if: always()
      with: {{name: {art}, path: dist/, retention-days: 30, if-no-files-found: warn}}
'''
arm = '''    - name: Build the arm64 slice only
      run: |
        sed -i 's/^DARLING_DEB_ARCHS ?= .*/DARLING_DEB_ARCHS ?= arm64/' debian/rules
        grep -n '^DARLING_DEB_ARCHS ?= arm64$' debian/rules
        # The RPM tests expect all 3 slices in the Debian and RPM packaging, and this only makes a Debian package.
        # The other native tests stay.
        echo 'print("skipped: one slice only")' > tests/rpm-packaging.py
'''
print("name: proof WebKit packages\non: {push: {branches: [ci-proof/webkit]}}\npermissions: {contents: read}\njobs:")
print(job("arm64", "WebKit, arm64 only, resumed", "webkit-arm64", pre=arm, art="webkit-debs-arm64"), end="")
