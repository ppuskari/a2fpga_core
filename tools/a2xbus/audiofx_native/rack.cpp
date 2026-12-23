#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_gui_basics/juce_gui_basics.h>
#include <atomic>
#include <thread>
#include <mutex>
#include <iostream>
#include <array>
#include <cmath>
#include <cstdlib>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
class Rack : public juce::Component, private juce::Timer {
    struct Slot { std::unique_ptr<juce::AudioPluginInstance> plugin; bool bypass=false; };
    juce::AudioPluginFormatManager formats;
    juce::KnownPluginList known;
    std::vector<Slot> slots;
    std::mutex lock;
    juce::ComboBox available, selected;
    juce::TextButton scan{"Scan VST"}, shell{"Scan shell..."}, add{"Add"}, remove{"Remove"}, up{"Up"}, down{"Down"}, editor{"Editor"}, bypass{"Slot bypass"}, save{"Save"}, load{"Load"};
    juce::ToggleButton master{"Master bypass"};
    juce::Slider input,output;
    juce::Label stats,info;
    std::unique_ptr<juce::DocumentWindow> editWindow;
    std::unique_ptr<juce::FileChooser> chooser, shellChooser;
    juce::Array<juce::PluginDescription> inventory;
    std::atomic<float> inGain{1},outGain{1},peaks[4]{};
    std::atomic<bool> dry{false};
    std::atomic<unsigned long long> blocks{0}, micros{0};
    void refresh(int index=-1){
        selected.clear(juce::dontSendNotification);
        for(size_t i=0;i<slots.size();++i)selected.addItem(juce::String(int(i+1))+" "+slots[i].plugin->getName()+(slots[i].bypass?" [bypass]":""),int(i+1));
        if(!slots.empty())selected.setSelectedItemIndex(juce::jlimit(0,int(slots.size())-1,index),juce::dontSendNotification);
    }
    std::unique_ptr<juce::AudioPluginInstance> make(const juce::PluginDescription& d){
        std::cerr<<"[ADD] requested "<<d.name<<" | "<<d.fileOrIdentifier<<" | UID "<<d.uniqueId<<" | version "<<d.version<<std::endl;
        juce::String err;
        std::cerr<<"[ADD] create begin"<<std::endl;
        auto p=formats.createPluginInstance(d,44100,256,err);
        if(!p){info.setText(err,juce::dontSendNotification);return {};}
        auto actual=p->getPluginDescription();
        std::cerr<<"[ADD] created "<<actual.name<<" | "<<actual.fileOrIdentifier<<" | UID "<<actual.uniqueId<<std::endl;
        if(actual.uniqueId!=d.uniqueId || actual.name!=d.name || actual.pluginFormatName!=d.pluginFormatName){
            info.setText("Plugin identity mismatch; see console",juce::dontSendNotification);return {};
        }
        auto l=p->getBusesLayout();
        const auto original=l;
        std::cerr<<"[ADD] native channels "<<p->getTotalNumInputChannels()<<"/"<<p->getTotalNumOutputChannels()<<std::endl;
        if(l.inputBuses.isEmpty()||l.outputBuses.isEmpty()){info.setText("Select a stereo effect, not an instrument",juce::dontSendNotification);return {};}
        l.inputBuses.set(0,juce::AudioChannelSet::stereo());l.outputBuses.set(0,juce::AudioChannelSet::stereo());
        for(int i=1;i<l.inputBuses.size();++i)l.inputBuses.set(i,juce::AudioChannelSet::disabled());
        for(int i=1;i<l.outputBuses.size();++i)l.outputBuses.set(i,juce::AudioChannelSet::disabled());
        if(l!=original){
            std::cerr<<"[ADD] layout negotiation begin"<<std::endl;
            if(!p->checkBusesLayoutSupported(l)||!p->setBusesLayout(l)){
                info.setText("Stereo layout rejected: "+d.name,juce::dontSendNotification);return {};
            }
        }
        if(p->getTotalNumInputChannels()!=2||p->getTotalNumOutputChannels()!=2){
            info.setText("Only two input/output channels supported",juce::dontSendNotification);return {};
        }
        std::cerr<<"[ADD] prepare begin"<<std::endl;
        p->setRateAndBufferSizeDetails(44100,256);p->prepareToPlay(44100,256);std::cerr<<"[ADD] prepare complete"<<std::endl;info.setText(p->getName()+" | latency "+juce::String(p->getLatencySamples())+" samples",juce::dontSendNotification);return p;
    }
    void populate(){
        inventory=known.getTypes();
        available.clear(juce::dontSendNotification);
        int i=1;
        for(auto& d:inventory)
            available.addItem(juce::String(i)+" | "+d.name+" | "+d.manufacturerName+" | "+d.pluginFormatName+" | "+juce::String(d.numInputChannels)+" in/"+juce::String(d.numOutputChannels)+" out | "+d.version,i),++i;
        if(i>1)available.setSelectedId(1);
        info.setText(juce::String(i-1)+" plugin classes found",juce::dontSendNotification);
    }
    void inspect(juce::AudioPluginFormat& f,const juce::String& path){
        if(!f.fileMightContainThisPluginType(path))return;
        std::cerr<<"Scanning "<<path.toStdString()<<std::endl;
        juce::OwnedArray<juce::PluginDescription> ds;
        f.findAllTypesForFile(ds,path);
        for(auto* d:ds){
            known.addType(*d);
            std::cerr<<"  "<<d->name.toStdString()<<" | "<<d->pluginFormatName.toStdString()<<" | UID "<<d->uniqueId<<std::endl;
        }
    }
    void scanAll(){
        for(int i=0;i<formats.getNumFormats();++i){
            auto* f=formats.getFormat(i);
            for(auto& path:f->searchPathsForPlugins(f->getDefaultLocationsToSearch(),true,false))inspect(*f,path);
        }
        populate();
    }
    void scanShell(){
        shellChooser=std::make_unique<juce::FileChooser>("Select WaveShell VST3 bundle or VST2 DLL",juce::File{},"*.vst3;*.dll");
        shellChooser->launchAsync(juce::FileBrowserComponent::openMode|juce::FileBrowserComponent::canSelectFiles|juce::FileBrowserComponent::canSelectDirectories,[this](const juce::FileChooser& fc){
            auto path=fc.getResult();if(path==juce::File{})return;
            for(int i=0;i<formats.getNumFormats();++i)inspect(*formats.getFormat(i),path.getFullPathName());
            populate();
        });
    }
    class EditorWindow:public juce::DocumentWindow{
    public: EditorWindow(juce::AudioProcessorEditor* e):DocumentWindow("Plugin editor",juce::Colours::darkgrey,closeButton){setUsingNativeTitleBar(true);setContentOwned(e,true);centreWithSize(getWidth(),getHeight());setVisible(true);}
        void closeButtonPressed()override{setVisible(false);}
    };
    void move(int delta){
        int i=selected.getSelectedItemIndex(),j=i+delta;
        if(i<0||j<0||j>=int(slots.size()))return;
        editWindow.reset();{std::lock_guard<std::mutex> g(lock);std::swap(slots[i],slots[j]);}refresh(j);
    }
    void preset(bool writing){
        chooser=std::make_unique<juce::FileChooser>(writing?"Save rack":"Load rack",juce::File{},"*.xml");
        chooser->launchAsync((writing?juce::FileBrowserComponent::saveMode|juce::FileBrowserComponent::warnAboutOverwriting:juce::FileBrowserComponent::openMode)|juce::FileBrowserComponent::canSelectFiles,[this,writing](const juce::FileChooser& fc){
            auto f=fc.getResult();if(f==juce::File{})return;
            if(writing){
                juce::XmlElement root("AudioFX");root.setAttribute("input",input.getValue());root.setAttribute("output",output.getValue());root.setAttribute("bypass",master.getToggleState());
                {std::lock_guard<std::mutex> g(lock);for(auto& s:slots){auto* n=root.createNewChildElement("Slot");n->setAttribute("bypass",s.bypass);n->addChildElement(s.plugin->getPluginDescription().createXml().release());juce::MemoryBlock b;s.plugin->getStateInformation(b);n->setAttribute("state",b.toBase64Encoding());}}
                info.setText(root.writeTo(f)?"Saved":"Save failed",juce::dontSendNotification);
            }else{
                auto root=juce::XmlDocument::parse(f);if(!root||!root->hasTagName("AudioFX"))return;
                std::vector<Slot> next;
                for(auto* n:root->getChildIterator()){
                    auto* x=n->getChildByName("PLUGIN");juce::PluginDescription d;
                    if(!x||!d.loadFromXml(*x))return;
                    auto p=make(d);if(!p)return;
                    juce::MemoryBlock b;if(!b.fromBase64Encoding(n->getStringAttribute("state")))return;
                    p->setStateInformation(b.getData(),int(b.getSize()));next.push_back({std::move(p),n->getBoolAttribute("bypass")});
                }
                editWindow.reset();{std::lock_guard<std::mutex> g(lock);slots.swap(next);}
                for(auto& s:next)s.plugin->releaseResources();
                input.setValue(root->getDoubleAttribute("input"));output.setValue(root->getDoubleAttribute("output"));master.setToggleState(root->getBoolAttribute("bypass"),juce::sendNotificationSync);refresh();
            }
        });
    }
public:
    Rack(){
        formats.addDefaultFormats();setSize(780,360);
        for(auto* c:std::initializer_list<juce::Component*>{&available,&selected,&scan,&shell,&add,&remove,&up,&down,&editor,&bypass,&save,&load,&master,&input,&output,&stats,&info})addAndMakeVisible(c);
        for(auto* s:{&input,&output}){s->setRange(-60,12,0.1);s->setValue(0);s->setTextValueSuffix(" dB");}
        input.onValueChange=[this]{inGain=juce::Decibels::decibelsToGain(float(input.getValue()));};
        output.onValueChange=[this]{outGain=juce::Decibels::decibelsToGain(float(output.getValue()));};
        master.onClick=[this]{dry=master.getToggleState();};
        scan.onClick=[this]{scanAll();};shell.onClick=[this]{scanShell();};
        add.onClick=[this]{int i=available.getSelectedId()-1;auto& ds=inventory;if(i<0||i>=ds.size())return;auto p=make(ds[i]);if(!p)return;{std::lock_guard<std::mutex> g(lock);slots.push_back({std::move(p),true});}refresh(int(slots.size())-1);};
        remove.onClick=[this]{int i=selected.getSelectedItemIndex();if(i<0)return;editWindow.reset();std::unique_ptr<juce::AudioPluginInstance> old;{std::lock_guard<std::mutex> g(lock);old=std::move(slots[i].plugin);slots.erase(slots.begin()+i);}old->releaseResources();refresh(i);};
        up.onClick=[this]{move(-1);};down.onClick=[this]{move(1);};
        bypass.onClick=[this]{int i=selected.getSelectedItemIndex();if(i<0)return;{std::lock_guard<std::mutex> g(lock);slots[i].bypass=!slots[i].bypass;}refresh(i);};
        editor.onClick=[this]{int i=selected.getSelectedItemIndex();if(i<0)return;editWindow.reset();auto* e=slots[i].plugin->createEditorIfNeeded();if(e)editWindow=std::make_unique<EditorWindow>(e);};
        save.onClick=[this]{preset(true);};load.onClick=[this]{preset(false);};
        startTimerHz(10);
    }
    void resized()override{
        auto r=getLocalBounds().reduced(12);auto a=r.removeFromTop(34);scan.setBounds(a.removeFromLeft(100));shell.setBounds(a.removeFromLeft(120));add.setBounds(a.removeFromRight(80));available.setBounds(a);
        a=r.removeFromTop(34);selected.setBounds(a.removeFromLeft(280));for(auto* b:{&up,&down,&remove,&editor,&bypass})b->setBounds(a.removeFromLeft(90));
        a=r.removeFromTop(40);master.setBounds(a.removeFromLeft(150));save.setBounds(a.removeFromLeft(90));load.setBounds(a.removeFromLeft(90));
        input.setBounds(r.removeFromTop(45));output.setBounds(r.removeFromTop(45));stats.setBounds(r.removeFromTop(50));info.setBounds(r.removeFromTop(30));
    }
    void timerCallback()override{
        stats.setText("Input L/R "+juce::String(peaks[0].load(),3)+" / "+juce::String(peaks[1].load(),3)+"   Output L/R "+juce::String(peaks[2].load(),3)+" / "+juce::String(peaks[3].load(),3)+"\nBlocks "+juce::String((juce::int64)blocks.load())+"   DSP us/block "+juce::String((juce::int64)micros.load()),juce::dontSendNotification);
    }
    void releaseForShutdown(){
        stopTimer();
        chooser.reset(); shellChooser.reset(); editWindow.reset();
        for(auto& s:slots)s.plugin->releaseResources();
        slots.clear();
    }
    void process(){
        juce::ScopedNoDenormals noDenormals;
        std::array<int16_t,512> raw{};juce::AudioBuffer<float> a(2,256);juce::MidiBuffer midi;
        while(std::cin.read(reinterpret_cast<char*>(raw.data()),1024)){
            auto start=juce::Time::getHighResolutionTicks();
            for(int c=0;c<2;++c){for(int i=0;i<256;++i)a.setSample(c,i,raw[2*i+c]/32768.f);peaks[c]=a.getMagnitude(c,0,256);}
            if(!dry.load()){
                a.applyGain(inGain.load());
                {std::lock_guard<std::mutex> g(lock);for(auto& s:slots)if(!s.bypass){midi.clear();s.plugin->processBlock(a,midi);}}
                a.applyGain(outGain.load());
            }
            for(int c=0;c<2;++c)peaks[c+2]=a.getMagnitude(c,0,256);
            for(int i=0;i<256;++i)for(int c=0;c<2;++c){float v=a.getSample(c,i);raw[2*i+c]=int16_t(std::lround(juce::jlimit(-32768.f,32767.f,std::isfinite(v)?v*32768.f:0.f)));}
            micros=static_cast<unsigned long long>(juce::Time::highResolutionTicksToSeconds(juce::Time::getHighResolutionTicks()-start)*1e6);++blocks;
            std::cout.write(reinterpret_cast<char*>(raw.data()),1024);std::cout.flush();if(!std::cout)break;
        }
        juce::MessageManager::callAsync([]{juce::JUCEApplicationBase::quit();});
    }
};
class App:public juce::JUCEApplication{
    class Window:public juce::DocumentWindow{
        bool closing=false;
    public:
        Window():DocumentWindow("A2XBus AudioFX R5-R2",juce::Colours::darkgrey,allButtons){setUsingNativeTitleBar(true);setResizable(true,false);}
        void closeButtonPressed()override{
            if(closing)return;
            closing=true;
            setName("AudioFX closing...");
            std::cerr<<"[LIFECYCLE] CLOSE_REQUEST"<<std::endl;
        }
    };
    std::unique_ptr<Window> window;
    std::thread dsp;
    Rack* rack=nullptr;
public:
    const juce::String getApplicationName()override{return "AudioFX Rack";}
    const juce::String getApplicationVersion()override{return "0.2";}
    void initialise(const juce::String&)override{
#ifdef _WIN32
        _setmode(_fileno(stdin),_O_BINARY);_setmode(_fileno(stdout),_O_BINARY);
#endif
        window=std::make_unique<Window>();rack=new Rack;window->setContentOwned(rack,true);window->centreWithSize(780,360);window->setVisible(true);
        dsp=std::thread([this]{rack->process();});
        std::cerr<<"[LIFECYCLE] READY"<<std::endl;
    }
    void systemRequestedQuit()override{if(window)window->closeButtonPressed();}
    void shutdown()override{
        std::cerr<<"[LIFECYCLE] joining DSP"<<std::endl;
        if(dsp.joinable())dsp.join();
        if(rack)rack->releaseForShutdown();
        window.reset();rack=nullptr;
        std::cerr<<"[LIFECYCLE] shutdown complete"<<std::endl;
    }
};
START_JUCE_APPLICATION(App)
