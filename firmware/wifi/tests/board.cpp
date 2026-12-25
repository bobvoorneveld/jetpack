#include <cstdio>
#include <cstring>
#include <string>
#define HOST_TEST
unsigned now=0;
unsigned millis(){return now;}
void delay(int){}
int digitalRead(int){return 1;}
void pinMode(int,int){}
constexpr int INPUT_PULLUP=1,LOW=0,NETWORK_PROV_SCHEME_BLE=1,NETWORK_PROV_SCHEME_HANDLER_FREE_BTDM=2,NETWORK_PROV_SECURITY_1=3,WIFI_STA=4,WL_CONNECTED=5,WIFI_IF_STA=6,ESP_OK=0;
struct wifi_config_t {struct {char ssid[33];}sta;};
int configResult=ESP_OK;
int esp_wifi_get_config(int,wifi_config_t*){return configResult;}
unsigned esp_random(){static unsigned x=42;return ++x;}
struct {unsigned getEfuseMac(){return 123;}} ESP;
struct {void begin(int,int,int,int){}} SPI;
struct Adafruit_GC9A01A {Adafruit_GC9A01A(int,int,int){} void begin(int){} void setTextColor(int){}void setTextSize(int){}void setCursor(int,int){}std::string screen;void print(const char*s){screen+=s;}void fillScreen(int){screen.clear();}};
void rgbLedWrite(int,int,int,int){}
struct {int state=0;void mode(int){} void begin(){} int status(){return state;}}WiFi;
struct { std::string proof,name;bool secure=false;void beginProvision(int a,int,int b,const char*p,const char*n,const char*,unsigned char*,bool){secure=a==1&&b==3;proof=p;name=n;}void endProvision(){} }WiFiProv;
#include "../JetpackWiFi/JetpackWiFi.ino"
int main(){setup();loop();if(!WiFiProv.secure||WiFiProv.name.find("PROV_")!=0||WiFiProv.proof.size()!=12||lcd.screen.find(WiFiProv.proof)==std::string::npos){puts("FAIL: missing secure BLE with displayed proof");return 1;}
WiFi.state=WL_CONNECTED;now=10000;loop();if(lcd.screen.find("Connected")==std::string::npos||lcd.screen.find(WiFiProv.proof)!=std::string::npos){puts("FAIL: hide proof on connect");return 1;}puts("PASS: sketch BLE / screen");
    WiFi.state=0;
    now=0;
    configResult=-1;
    setup();
    if(lcd.screen!="Radio error"){puts("FAIL: missing radio error at setup");return 1;}
    for(unsigned time : {0u,30000u,300000u}){
        now=time;
        loop();
        if(lcd.screen!="Radio error"){
            std::fprintf(stderr,"FAIL: expected Radio error at %u ms, got %s\n",now,lcd.screen.c_str());
            return 1;
        }
    }
    puts("PASS: radio error stays visible");
}
