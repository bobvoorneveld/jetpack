#ifndef HOST_TEST
#include <WiFi.h>
#include <WiFiProv.h>
#include <esp_wifi.h>
#include <esp_random.h>
#include <Adafruit_GC9A01A.h>
#if CORE_DEBUG_LEVEL > 0
#error Use Core Debug Level None: WiFiProv can log the proof at higher levels.
#endif
#endif
#include "Setup.h"
Adafruit_GC9A01A lcd(10,9,13);
SetupFlow flow;
char proof[13]={}, nameBLE[16]={};
bool retry=false;
bool radioError=false;
struct BoardRadio {
    void connectSaved(){WiFi.begin();}
    void provision(const char* p){
        WiFiProv.beginProvision(NETWORK_PROV_SCHEME_BLE,NETWORK_PROV_SCHEME_HANDLER_FREE_BTDM,
            NETWORK_PROV_SECURITY_1,p,nameBLE,nullptr,nullptr,retry);
    }
    void stop(){WiFiProv.endProvision();}
} radio;
void lineAt(int y,const char* s,int size){
    lcd.setTextSize(size);lcd.setCursor(120-int(strlen(s))*3*size,y);lcd.print(s);
}
void setup(){
    SPI.begin(12,-1,11,10);lcd.begin(8000000);lcd.fillScreen(0x0083);lcd.setTextColor(0x3f7f);
    pinMode(0,INPUT_PULLUP);lineAt(80,"JETPACK",3);lineAt(125,"Wi-Fi test",2);
    lineAt(157,"BOOT: new Wi-Fi",2);
    delay(1200);retry=digitalRead(0)==LOW;delay(1000);retry=retry && digitalRead(0)==LOW;
    WiFi.mode(WIFI_STA);
    bool saved=false;
    {
        wifi_config_t cfg{};
        if(esp_wifi_get_config(WIFI_IF_STA,&cfg)!=ESP_OK){
            radioError=true;
            lcd.fillScreen(0x0083);lineAt(110,"Radio error",2);return;
        }
        saved=cfg.sta.ssid[0]!=0;
    }
    snprintf(nameBLE,sizeof(nameBLE),"PROV_JP%04X",unsigned(ESP.getEfuseMac()&0xffff));
    const char alphabet[]="ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    for(int i=0;i<12;i++)proof[i]=alphabet[esp_random()&31];
    flow.start(radio,saved,millis(),proof,retry);
}
void loop(){
    if(radioError){delay(30);return;}
    const uint32_t now=millis();bool online=WiFi.status()==WL_CONNECTED;
    flow.tick(radio,online,now);
    static int last=-1;
    int state=online?1:flow.active?2:now-flow.began<30000?3:4;
    if(last!=state){
        last=state;lcd.fillScreen(0x0083);lineAt(40,"JETPACK",2);
        if(state==2){lineAt(76,nameBLE,2);lineAt(110,"BLE proof",2);lineAt(138,proof,2);lineAt(180,"5 min setup",2);}
        else if(state==1){lineAt(107,"Connected",3);lineAt(150,"Wi-Fi",2);}
        else if(state==3)lineAt(110,"Connecting",2);
        else {lineAt(96,"Offline",3);lineAt(143,"Restart setup",2);}
    }
    int phase=(now%3000)/30;int value=2+(phase>50?100-phase:phase);
    rgbLedWrite(48,0,value,value);delay(30);
}
