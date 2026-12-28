#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <dlfcn.h>
#include <webkit2/webkit2.h>
#include <string>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <vector>
#include <unistd.h>
static const char* assets;
static std::string book,format,cache_directory,original_name;
static WebKitWebView* view;
static bool opened=false,location=false,search=false;
static std::string proof,saved="null";
static GtkWidget* probe_window;
static gint64 started;
static long web_rss(int pid){
 std::ifstream children("/proc/"+std::to_string(pid)+"/task/"+std::to_string(pid)+"/children");int child;long result=0;
 while(children>>child){std::ifstream name("/proc/"+std::to_string(child)+"/comm");std::string comm;std::getline(name,comm);if(comm.rfind("WebKitWebProc",0)==0){std::ifstream status("/proc/"+std::to_string(child)+"/status");std::string line;while(std::getline(status,line))if(line.rfind("VmRSS:",0)==0){std::istringstream value(line.substr(6));long rss=0;value>>rss;result+=rss;}}result+=web_rss(child);}return result;
}
static bool image_only(){return format=="cbz"||format=="cbr"||original_name.find("image-only.pdf")!=std::string::npos;}
static void js(const char* text){webkit_web_view_evaluate_javascript(view,text,-1,nullptr,nullptr,nullptr,nullptr,nullptr);}
// Only the interactive format proofs require input injection. Diagnose
// prerequisites before opening a book instead of timing out in JavaScript.
[[noreturn]] static void input_failure(const char* reason) {
  std::fprintf(stderr, "PROBE_INPUT_UNAVAILABLE %s\n", reason);
  std::exit(2);
}

struct ProbeInput {
  using Motion = int (*)(Display*, int, int, int, unsigned long);
  using Input = int (*)(Display*, unsigned int, int, unsigned long);
  using Focus = int (*)(Display*, Window, int, Time);
  using Query = Bool (*)(Display*, int*, int*, int*, int*);

  Display* display;
  Motion motion;
  Input button;
  Input keyboard;
  Focus focus;

  ProbeInput() {
    auto* gdk = gdk_display_get_default();
    if (!GDK_IS_X11_DISPLAY(gdk))
      input_failure("Use an X11 display with GDK_BACKEND=x11 under Xvfb");
    display = gdk_x11_display_get_xdisplay(gdk);
    auto* xtest = dlopen("libXtst.so.6", RTLD_NOW | RTLD_LOCAL);
    if (!xtest) input_failure("Missing libXtst.so.6");
    motion = reinterpret_cast<Motion>(dlsym(xtest, "XTestFakeMotionEvent"));
    button = reinterpret_cast<Input>(dlsym(xtest, "XTestFakeButtonEvent"));
    keyboard = reinterpret_cast<Input>(dlsym(xtest, "XTestFakeKeyEvent"));
    focus = reinterpret_cast<Focus>(dlsym(RTLD_DEFAULT, "XSetInputFocus"));
    auto query = reinterpret_cast<Query>(dlsym(xtest, "XTestQueryExtension"));
    if (!motion || !button || !keyboard || !focus || !query)
      input_failure("Missing X11 or XTest input functions");
    int event, error, major, minor;
    if (!query(display, &event, &error, &major, &minor))
      input_failure("The X server does not support the XTEST extension");
  }
};

static const ProbeInput& probe_input() {
  static const ProbeInput input;
  return input;
}

static void annotation_input(JSCValue* message) {
 auto* window=gtk_widget_get_window(GTK_WIDGET(view));
 auto* display=gtk_widget_get_display(GTK_WIDGET(view));
 if(!window) input_failure("The reader window is unavailable");
 const auto& [native, motion, button, keyboard, focus] = probe_input();
 gtk_widget_grab_focus(GTK_WIDGET(view));
 focus(native,gdk_x11_window_get_xid(gtk_widget_get_window(probe_window)),RevertToParent,CurrentTime);
 g_autoptr(JSCValue) key=jsc_value_object_get_property(message,"key");
 if(jsc_value_is_string(key)){
  g_autofree char* name=jsc_value_to_string(key);
  GdkKeymapKey* codes=nullptr;
  gint count=0;
  if(gdk_keymap_get_entries_for_keyval(gdk_keymap_get_for_display(display),gdk_keyval_from_name(name),&codes,&count)&&count>0){
   keyboard(native,codes[0].keycode,True,0);
   keyboard(native,codes[0].keycode,False,0);
  } else {
    input_failure("No keycode for requested key");
  }
  g_free(codes);
 }else{
  int origin_x,origin_y;
  gdk_window_get_origin(window,&origin_x,&origin_y);
  const auto coordinate=[message](const char* name){
   g_autoptr(JSCValue) number=jsc_value_object_get_property(message,name);
   return jsc_value_is_number(number)?jsc_value_to_int32(number):-1;
  };
  const auto valid=[window](int x,int y){
   return x>=0&&y>=0&&x<gdk_window_get_width(window)&&y<gdk_window_get_height(window);
  };
  const int x=coordinate("x"),y=coordinate("y"),end_x=coordinate("endX"),end_y=coordinate("endY");
  if(!valid(x,y)) input_failure("Input coordinates outside the reader window");
  motion(native,DefaultScreen(native),origin_x+x,origin_y+y,0);
  button(native,1,True,0);
  if(valid(end_x,end_y)){
   motion(native,DefaultScreen(native),origin_x+(x+end_x)/2,origin_y+(y+end_y)/2,45);
   motion(native,DefaultScreen(native),origin_x+end_x,origin_y+end_y,45);
  }
  button(native,1,False,20);
 }
 gdk_display_flush(display);
}
static void message(WebKitUserContentManager*,WebKitJavascriptResult* result,gpointer){auto* value=webkit_javascript_result_get_js_value(result);g_autofree char* text=jsc_value_to_string(value);printf("%s\n",text);fflush(stdout);
 if(strstr(text,"\"type\":\"ready\"")){std::string command="window.nativeSavedProof="+saved+";busybooks.dispatch({action:'open',format:'"+format+"',labels:{printPage:'Print page',page:'Page'},title:'BusyBooks fixture',appearance:{publisher:false,size:22,flow:'paginated'},anchor:window.nativeSavedProof?.anchor,annotations:window.nativeSavedProof?.annotations??[]})";js(command.c_str());}
 if(strstr(text,"\"type\":\"opened\"")){opened=true;printf("FIRST_USABLE_MS %lld\n",static_cast<long long>((g_get_monotonic_time()-started)/1000));if(!proof.empty()){std::ifstream file(proof);const std::string script((std::istreambuf_iterator<char>(file)),{});js(script.c_str());}else if(image_only())js("busybooks.dispatch({action:'thumbnailWindow',pages:[0],request:1})");else js("busybooks.dispatch({action:'search',query:'library'})");}
 if(strstr(text,"\"type\":\"location\""))location=true;
 if(strstr(text,"\"type\":\"match\"")||strstr(text,"\"type\":\"matches\""))search=true;
 if(proof.empty()&&strstr(text,"\"type\":\"searchDone\"")){printf("PROBE_RESULT opened=%d location=%d search=%d\n",opened,location,search);gtk_main_quit();}
 if(proof.empty()&&image_only()&&strstr(text,"\"type\":\"thumbnail\"")){search=true;printf("PROBE_RESULT opened=%d location=%d image=%d\n",opened,location,search);gtk_main_quit();}
 if(proof.rfind("reject:",0)==0&&strstr(text,"\"type\":\"error\"")){search=strstr(text,proof.substr(7).c_str())!=nullptr;opened=location=search;printf("PROBE_EXPECTED_REJECTION %d\n",search);gtk_main_quit();}
 if(strstr(text,"\"type\":\"formatProof\"")){search=strstr(text,"\"passed\":true")!=nullptr;gtk_main_quit();}
 if(strstr(text,"\"type\":\"formatResize\"")){gtk_window_resize(GTK_WINDOW(probe_window),720,560);}
 if(strstr(text,"\"type\":\"formatAnnotationInput\"")){
  g_autoptr(JSCValue) input=jsc_value_new_from_json(jsc_value_get_context(value),text);
  annotation_input(input);
 }
 if(strstr(text,"\"type\":\"formatMetric\"")){printf("WEBKIT_RSS_KIB %ld\n",web_rss(getpid()));fflush(stdout);}
}
static void scheme(WebKitURISchemeRequest* r,gpointer){const char* rel=webkit_uri_scheme_request_get_path(r);std::string path; if(strcmp(rel,"/publication")==0)path=book; else if(strcmp(rel,"/book-index")==0||strncmp(rel,"/book/",6)==0){path=strcmp(rel,"/book-index")==0?cache_directory+".json":cache_directory+"/"+std::string(rel+6);}else path=std::string(assets)+rel;g_autoptr(GFile) file=g_file_new_for_path(path.c_str());g_autoptr(GError) error=nullptr;auto* stream=g_file_read(file,nullptr,&error);if(!stream){webkit_uri_scheme_request_finish_error(r,error);return;}const char* mime=g_str_has_suffix(rel,".html")?"text/html":g_str_has_suffix(rel,".css")?"text/css":g_str_has_suffix(rel,".js")||g_str_has_suffix(rel,".mjs")?"text/javascript":"application/octet-stream";webkit_uri_scheme_request_finish(r,G_INPUT_STREAM(stream),-1,mime);g_object_unref(stream);}
static gboolean timeout(gpointer){fprintf(stderr,"PROBE_TIMEOUT\n");gtk_main_quit();return G_SOURCE_REMOVE;}
int main(int argc,char**argv){if(argc<5)return 2;book=argv[1];format=argv[2];assets=argv[3];cache_directory=argv[4];if(argc>5)proof=argv[5];if(argc>7)original_name=argv[7];else original_name=book;if(argc>6&&*argv[6]){std::ifstream file(argv[6]);saved=std::string((std::istreambuf_iterator<char>(file)),{});}gtk_init(&argc,&argv);
 if (!proof.empty() && proof.rfind("reject:", 0) != 0) probe_input();
 auto* context=webkit_web_context_new_ephemeral();webkit_web_context_set_cache_model(context,WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER);webkit_web_context_register_uri_scheme(context,"busybooks",scheme,nullptr,nullptr);auto* security=webkit_web_context_get_security_manager(context);webkit_security_manager_register_uri_scheme_as_secure(security,"busybooks");webkit_security_manager_register_uri_scheme_as_cors_enabled(security,"busybooks");auto* manager=webkit_user_content_manager_new();webkit_user_content_manager_register_script_message_handler(manager,"busybooks");g_signal_connect(manager,"script-message-received::busybooks",G_CALLBACK(message),nullptr);view=WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW,"web-context",context,"user-content-manager",manager,nullptr));probe_window=gtk_window_new(GTK_WINDOW_TOPLEVEL);gtk_window_set_title(GTK_WINDOW(probe_window),"BusyBooks Engine Probe");gtk_window_set_default_size(GTK_WINDOW(probe_window),1000,700);gtk_container_add(GTK_CONTAINER(probe_window),GTK_WIDGET(view));gtk_widget_show_all(probe_window);started=g_get_monotonic_time();webkit_web_view_load_uri(view,"busybooks://reader/index_linux.html");g_timeout_add_seconds(proof.empty()?35:120,timeout,nullptr);gtk_main();gtk_widget_destroy(probe_window);g_object_unref(manager);g_object_unref(context);return opened&&location&&search?0:1;}
