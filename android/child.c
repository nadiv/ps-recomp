// libplay.so: the executable a run starts its children (convert, mid-load
// VU, learned) from on Android (core/self.odin). The app itself is
// libmain.so inside app_process64, which cannot be exec'd as `play`; this
// links libmain.so (found beside it, rpath $ORIGIN) and enters it at
// ps_child_main (play/main_android.odin) with its own argv.
int ps_child_main(int argc, char **argv);

int main(int argc, char **argv) {
	return ps_child_main(argc, argv);
}
