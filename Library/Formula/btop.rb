class Btop < Formula
  desc "TUI resource monitor with graphs and process list"
  homepage "https://github.com/aristocratos/btop"
  url "https://github.com/aristocratos/btop/archive/66b87311b3264427070305d6e1d9ec96ff93604e.tar.gz"
  version "1.4.3"
  sha256 "f16fc743b1b46af08cbefb15e8b03638c1d2e8ed9b1bf7eec5822c5717fe8d55"
  license "Apache-2.0"

  # Nothing here was built on Tiger: <Availability.h> (used by btop's macOS
  # collector) first shipped in Leopard, and every test ran on 10.5.8.
  depends_on :macos => :leopard

  # libstdc++ and libgcc_s from gcc-14 are linked dynamically: runtime dependency.
  depends_on "gcc"
  # gmake is newer than Apple's make 3.81; build-time only.
  depends_on "make" => :build

  # The source is the head of aristocratos/btop#1154 ("PowerPC + old macOS
  # support"), which is not merged upstream, plus two local patches applied
  # from __END__:
  #
  #   1. btop_tools.cpp: O_CLOEXEC is missing from the Leopard SDK. Open
  #      /dev/tty and set FD_CLOEXEC with fcntl() when the flag is absent.
  #   2. PowerPC: do not link IOKit/CoreFoundation. They load Apple's
  #      libstdc++ next to gcc-14's, and the weak std::locale symbols merge
  #      across the two, killing btop during static initialization. Intel
  #      builds are unchanged.
  #
  # Keep the build sequential: btop's Makefile derives its job count from
  # hw.ncpu, and a parallel build has not been tested on these machines.

  patch :DATA

  def install
    # Build with gcc-14 rather than Apple's gcc-4.2.
    gcc = Formula["gcc"].opt_bin
    ENV["CC"] = "#{gcc}/gcc-14"
    ENV["CXX"] = "#{gcc}/g++-14"

    ENV.deparallelize
    system "gmake", "-j1"
    system "gmake", "install", "PREFIX=#{prefix}"
  end

  def caveats; <<-EOS.undent
    This formula builds the head of aristocratos/btop#1154 ("PowerPC + old
    macOS support"), which is not merged upstream, plus two local patches.
    It is not the 1.4.3 release tarball.

    Built and tested on a PowerBook G4 running Leopard 10.5.8.

    On PowerPC, IOKit and CoreFoundation are not linked, so two features are
    unavailable:

      - battery state
      - per-disk I/O statistics (read/write throughput)

    Disk sizes and usage are still shown, collected through getmntinfo/statfs.
    EOS
  end

  test do
    assert_match "btop version", shell_output("#{bin}/btop --version")

    if Hardware::CPU.ppc?
      # Patch 2 keeps IOKit/CoreFoundation out of the PowerPC link. They pull
      # in Apple's libstdc++ next to gcc-14's and corrupt std::locale.
      assert_no_match(/CoreFoundation|IOKit/, shell_output("/usr/bin/otool -L #{bin}/btop"))
    end

    # Smoke test in a pty: btop must get past static init, draw at least one
    # frame and quit on "q". The locale corruption kills it before drawing.
    # "raw" makes the pty deliver the key before btop sets its own modes.
    typescript = Pathname.pwd/"btop.typescript"
    script = "/usr/bin/script -q #{typescript} /bin/sh -c " \
             "'stty rows 30 cols 100 raw -echo; exec #{bin}/btop'"
    pipe_output("(sleep 3; printf q) | #{script}", nil, 0)

    output = typescript.read
    output.force_encoding("BINARY")
    assert_no_match(/ERROR/, output)
    assert_match(/cpu/i, output)
    assert_operator typescript.size, :>, 4096
  end
end

__END__
From: Tigerbrew PowerPC effort
Subject: [PATCH] btop_tools: keep /dev/tty close-on-exec without O_CLOEXEC

O_CLOEXEC is not declared in <fcntl.h> on Mac OS X Leopard (Darwin 9)
nor by GCC's headers, so src/btop_tools.cpp fails to compile:

  src/btop_tools.cpp:100:68: error: 'O_CLOEXEC' was not declared in this scope;
  did you mean 'FD_CLOEXEC'?

O_CLOEXEC is only used to mark the /dev/tty descriptor close-on-exec. When
the flag is not available, open the file and set FD_CLOEXEC with fcntl()
instead of defining O_CLOEXEC to 0, which would silently drop the flag.
It is the only use site in the tree.

Verified on PowerBook G4, Leopard 10.5.8 (Darwin 9.8.0, powerpc),
g++-14 (Tigerbrew gcc 14.2.0): btop_tools.cpp compiles and the whole build
links.

diff --git a/src/btop_tools.cpp b/src/btop_tools.cpp
index 91e0d6e..f9cf64b 100644
--- a/src/btop_tools.cpp
+++ b/src/btop_tools.cpp
@@ -97,7 +97,14 @@ namespace Term {
 		struct winsize wsize {};
 		if (uses_dev_tty || ioctl(STDOUT_FILENO, TIOCGWINSZ, &wsize) < 0 || (wsize.ws_col == 0 && wsize.ws_row == 0)) {
 			Logger::error(R"(Couldn't determine terminal size of "STDOUT_FILENO"!)");
-			auto dev_tty = open("/dev/tty", O_RDONLY | O_CLOEXEC);
+			#ifdef O_CLOEXEC
+				auto dev_tty = open("/dev/tty", O_RDONLY | O_CLOEXEC);
+			#else
+				// O_CLOEXEC is not declared before Darwin 11: open the file and
+				// set close-on-exec with fcntl() instead of dropping the flag.
+				auto dev_tty = open("/dev/tty", O_RDONLY);
+				if (dev_tty != -1) fcntl(dev_tty, F_SETFD, FD_CLOEXEC);
+			#endif
 			if (dev_tty != -1) {
 				ioctl(dev_tty, TIOCGWINSZ, &wsize);
 				close(dev_tty);
From: Tigerbrew PowerPC effort
Subject: [PATCH] PowerPC: do not link IOKit/CoreFoundation

On Leopard PowerPC, linking IOKit/CoreFoundation loads Apple's
/usr/lib/libstdc++.6.0.4.dylib next to the libstdc++ from gcc-14. The weak
std::locale symbols merge across the two libraries and btop dies with
SIGBUS during static initialization (std::regex / num_get).

Patch out CoreFoundation/IOKit on PowerPC:

  - Makefile: drop -framework IOKit -framework CoreFoundation
  - btop.cpp: get the locale from LC_ALL/LC_CTYPE/LANG with setlocale()
  - btop_collect.cpp: no battery through IOKit and no per-disk I/O counters;
    disk sizes still come from getmntinfo/statfs

All changes are under __POWERPC__; Intel builds are unchanged.

Verified on PowerBook G4, Leopard 10.5.8, g++-14: btop starts, draws and
quits cleanly in a pty, and otool -L shows no CoreFoundation/IOKit.

diff --git a/Makefile b/Makefile
index 2681aa7..28ca181 100644
--- a/Makefile
+++ b/Makefile
@@ -115,7 +115,13 @@ else ifeq ($(PLATFORM_LC),$(filter $(PLATFORM_LC),freebsd midnightbsd))
 else ifeq ($(PLATFORM_LC),macos)
 	PLATFORM_DIR := osx
 	THREADS	:= $(shell sysctl -n hw.ncpu || echo 1)
+ifeq ($(shell uname -p),powerpc)
+	# PowerPC: linking IOKit/CoreFoundation loads Apple's libstdc++ next to
+	# the one from gcc-14 and corrupts std::locale.
+	override ADDFLAGS += -Wno-format-truncation
+else
 	override ADDFLAGS += -framework IOKit -framework CoreFoundation -Wno-format-truncation
+endif
 	SU_GROUP := wheel
 else ifeq ($(PLATFORM_LC),openbsd)
 	PLATFORM_DIR := openbsd
diff --git a/src/btop.cpp b/src/btop.cpp
index f604580..a929177 100644
--- a/src/btop.cpp
+++ b/src/btop.cpp
@@ -41,7 +41,9 @@ tab-size = 4
 #include <semaphore>
 
 #ifdef __APPLE__
+	#ifndef __POWERPC__
 	#include <CoreFoundation/CoreFoundation.h>
+	#endif
 	#include <mach-o/dyld.h>
 	#include <limits.h>
 #endif
@@ -910,7 +912,7 @@ int main(const int argc, const char** argv) {
 			}
 		}
 	//
-	#ifdef __APPLE__
+	#if defined(__APPLE__) && !defined(__POWERPC__)
 		if (found.empty()) {
 			CFLocaleRef cflocale = CFLocaleCopyCurrent();
 			CFStringRef id_value = (CFStringRef)CFLocaleGetValue(cflocale, kCFLocaleIdentifier);
@@ -930,6 +932,25 @@ int main(const int argc, const char** argv) {
 				Logger::warning("Failed to set macos locale, continuing anyway.");
 			}
 		}
+	#elif defined(__POWERPC__)
+		// PowerPC: no CoreFoundation, POSIX locale only.
+		if (found.empty()) {
+			const char *env_lang = std::getenv("LC_ALL");
+			if (env_lang == nullptr) env_lang = std::getenv("LC_CTYPE");
+			if (env_lang == nullptr) env_lang = std::getenv("LANG");
+			std::string cur_locale = (env_lang != nullptr ? env_lang : "");
+			if (cur_locale.find("UTF-8") == std::string::npos
+				and cur_locale.find("utf8") == std::string::npos
+				and cur_locale.find("UTF8") == std::string::npos) {
+				cur_locale = "en_US.UTF-8";
+			}
+			if (std::setlocale(LC_ALL, cur_locale.c_str()) != nullptr) {
+				Logger::debug("Setting LC_ALL=" + cur_locale);
+			}
+			else {
+				Logger::warning("Failed to set locale, continuing anyway.");
+			}
+		}
 	#else
 		if (found.empty() and cli.force_utf) {
 			Logger::warning("No UTF-8 locale detected! Forcing start with --force-utf argument.");
diff --git a/src/osx/btop_collect.cpp b/src/osx/btop_collect.cpp
index 1ef004e..5552c2a 100644
--- a/src/osx/btop_collect.cpp
+++ b/src/osx/btop_collect.cpp
@@ -17,8 +17,13 @@ tab-size = 4
 */
 
 #include <Availability.h>
+#ifndef __POWERPC__
+// PowerPC: do not link IOKit/CoreFoundation. They load Apple's libstdc++
+// (through libobjc/libauto) next to the one from gcc-14, and the weak
+// std::locale symbols merge -> heap corruption.
 #include <CoreFoundation/CoreFoundation.h>
 #include <IOKit/IOKitLib.h>
+#endif
 #include <arpa/inet.h>
 #include <libproc.h>
 #include <mach/mach.h>
@@ -189,7 +194,11 @@ namespace Shared {
 namespace Cpu {
 	string cpuName;
 	string cpuHz;
+#ifdef __POWERPC__
+	bool has_battery = false;  // no battery through IOKit on PowerPC
+#else
 	bool has_battery = true;
+#endif
 	bool macM1 = false;
 	tuple<int, float, long, string> current_bat;
 
@@ -363,6 +372,7 @@ namespace Cpu {
 		return core_map;
 	}
 
+#ifndef __POWERPC__
 	class IOPSInfo_Wrap {
 		CFTypeRef data;
 	public:
@@ -421,6 +431,10 @@ namespace Cpu {
 		}
 		return {percent, -1, seconds, status};
 	}
+#else
+	// PowerPC: no battery. Degraded feature on this platform.
+	auto get_battery() -> tuple<int, float, long, string> { return {0, 0, 0, ""}; }
+#endif
 
 	auto collect(bool no_update) -> cpu_info & {
 		if (Runner::stopping or (no_update and not current_cpu.cpu_percent.at("total").empty()))
@@ -535,6 +549,7 @@ namespace Mem {
 		return Shared::totalMem;
 	}
 
+#ifndef __POWERPC__
 	int64_t getCFNumber(CFDictionaryRef dict, const void *key) {
 		CFNumberRef ref = (CFNumberRef)CFDictionaryGetValue(dict, key);
 		if (ref) {
@@ -643,6 +658,8 @@ namespace Mem {
 		}
 	}
 
+#endif  // __POWERPC__ (IOKit disk block)
+
 	auto collect(bool no_update) -> mem_info & {
 		if (Runner::stopping or (no_update and not current_mem.percent.at("used").empty()))
 			return current_mem;
@@ -807,7 +824,9 @@ namespace Mem {
 					mem.disks_order.push_back(name);
 
 			disk_ios = 0;
+#ifndef __POWERPC__
 			collect_disk(disks, mapping);
+#endif
 
 			old_uptime = uptime;
 		}
