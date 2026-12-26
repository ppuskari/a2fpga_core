#include <juce_audio_processors/juce_audio_processors.h>
#include <iostream>
#include <memory>
#include <vector>
#include <array>
#include <cstdint>
#include <cmath>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
int main(int argc,char** argv) {
    juce::ScopedJuceInitialiser_GUI init;
    juce::AudioPluginFormatManager formats;
    formats.addDefaultFormats();
    juce::KnownPluginList known;
    bool scan=argc>=2 && std::string(argv[1])=="scan";
    bool run=argc>=2 && std::string(argv[1])=="process";
    bool probe=argc==4 && std::string(argv[1])=="probe";
    if (!scan && !run && !probe) {std::cerr<<"scan [path] | probe path UID | process [plugin path and UID pairs]\n";return 2;}
    auto inspect=[&](const juce::String& path){
        for(int i=0;i<formats.getNumFormats();++i){
            auto* f=formats.getFormat(i);
            if(!f->fileMightContainThisPluginType(path))continue;
            juce::OwnedArray<juce::PluginDescription> types;
            f->findAllTypesForFile(types,path);
            for(auto* d:types)known.addType(*d);
        }
    };
    if(scan){
        if(argc>2)for(int i=2;i<argc;++i)inspect(juce::String::fromUTF8(argv[i]));
        else for(int i=0;i<formats.getNumFormats();++i){
            auto* f=formats.getFormat(i);
            for(auto& path:f->searchPathsForPlugins(f->getDefaultLocationsToSearch(),true,false))inspect(path);
        }
        for(auto& d:known.getTypes()){
            juce::DynamicObject::Ptr obj=new juce::DynamicObject();
            obj->setProperty("name",d.name);obj->setProperty("path",d.fileOrIdentifier);
            obj->setProperty("uid",d.uniqueId);obj->setProperty("format",d.pluginFormatName);
            std::cout<<juce::JSON::toString(juce::var(obj.get()),true).toStdString()<<"\n";
        }
        return 0;
    }
    if((argc-2)%2){std::cerr<<"path/UID pairs required\n";return 2;}
    std::vector<std::unique_ptr<juce::AudioPluginInstance>> plugins;
    for(int i=2;i<argc;i+=2){
        auto path=juce::String::fromUTF8(argv[i]);auto uid=juce::String(argv[i+1]).getIntValue();
        std::cerr<<"[PROBE] inspect begin\n";
        inspect(path);bool found=false;
        std::cerr<<"[PROBE] inspect complete\n";
        for(auto& d:known.getTypes()){
            if(d.fileOrIdentifier!=path || d.uniqueId!=uid)continue;
            juce::String error;
            std::cerr<<"[PROBE] create begin "<<d.name<<" UID "<<d.uniqueId<<std::endl;
            auto p=formats.createPluginInstance(d,44100,256,error);
            if(!p){std::cerr<<error<<"\n";return 3;}
            std::cerr<<"[PROBE] create complete "<<p->getName()<<std::endl;
            if(probe){
                auto actual=p->getPluginDescription();
                if(actual.uniqueId!=d.uniqueId || actual.name!=d.name){std::cerr<<"[PROBE] identity mismatch\n";return 3;}
                std::cerr<<"[PROBE] identity verified; destroying instance"<<std::endl;
                p.reset();
                std::cerr<<"[PROBE] destruction complete"<<std::endl;
                return 0;
            }
            auto layout=p->getBusesLayout();
            if(layout.inputBuses.isEmpty()||layout.outputBuses.isEmpty()){std::cerr<<"not an effect\n";return 3;}
            layout.inputBuses.set(0,juce::AudioChannelSet::stereo());
            layout.outputBuses.set(0,juce::AudioChannelSet::stereo());
            for(int b=1;b<layout.inputBuses.size();++b)layout.inputBuses.set(b,juce::AudioChannelSet::disabled());
            for(int b=1;b<layout.outputBuses.size();++b)layout.outputBuses.set(b,juce::AudioChannelSet::disabled());
            if(!p->setBusesLayout(layout)){std::cerr<<"stereo layout rejected\n";return 3;}
            p->setRateAndBufferSizeDetails(44100,256);p->prepareToPlay(44100,256);
            plugins.push_back(std::move(p));found=true;break;
        }
        if(!found){std::cerr<<"plugin UID not found\n";return 3;}
    }
#ifdef _WIN32
    _setmode(_fileno(stdin),_O_BINARY);_setmode(_fileno(stdout),_O_BINARY);
#endif
    std::array<int16_t,512> raw{};
    juce::AudioBuffer<float> audio(2,256);
    juce::MidiBuffer midi;
    while(std::cin.read(reinterpret_cast<char*>(raw.data()),1024)){
        for(int i=0;i<256;++i)for(int c=0;c<2;++c)audio.setSample(c,i,raw[2*i+c]/32768.0f);
        for(auto& p:plugins){midi.clear();p->processBlock(audio,midi);}
        for(int i=0;i<256;++i)for(int c=0;c<2;++c){
            float v=audio.getSample(c,i);
            raw[2*i+c]=static_cast<int16_t>(std::lround(juce::jlimit(-32768.0f,32767.0f,std::isfinite(v)?v*32768.0f:0.0f)));
        }
        std::cout.write(reinterpret_cast<char*>(raw.data()),1024);std::cout.flush();
        if(!std::cout)break;
    }
    for(auto& p:plugins)p->releaseResources();
    return 0;
}
