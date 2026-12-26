string(FIND "${source}" "#include <cstdio> // AudioFX R4 trace" trace_header)
if(trace_header EQUAL -1)
  set(source "#include <cstdio> // AudioFX R4 trace\n${source}")
endif()
replace_checked([==[        pf3.loadFrom (factory.get());]==] [==[        std::fputs ("[VST3] factory interface query begin\n", stderr); std::fflush (stderr);
        pf3.loadFrom (factory.get());]==])
replace_checked([==[        if (pf3 != nullptr)
            pf3->setHostContext (host->getFUnknown());]==] [==[        std::fputs ("[VST3] setHostContext begin\n", stderr); std::fflush (stderr);
        if (pf3 != nullptr)
            pf3->setHostContext (host->getFUnknown());]==])
replace_checked([==[        const auto classIdx = module.getClassIndex();]==] [==[        std::fputs ("[VST3] resolve class CID begin\n", stderr); std::fflush (stderr);
        const auto classIdx = module.getClassIndex();]==])
replace_checked([==[        if (! component.loadFrom (factory.get(), module.getSelectedCid()) || component == nullptr)]==] [==[        std::fputs ("[VST3] create component begin\n", stderr); std::fflush (stderr);
        if (! component.loadFrom (factory.get(), module.getSelectedCid()) || component == nullptr)]==])
replace_checked([==[        if (warnOnFailure (component->initialize (host->getFUnknown())) != kResultOk)]==] [==[        std::fputs ("[VST3] initialize component begin\n", stderr); std::fflush (stderr);
        if (warnOnFailure (component->initialize (host->getFUnknown())) != kResultOk)]==])
replace_checked([==[        editController.loadFrom (component.get());]==] [==[        std::fputs ("[VST3] query integrated controller begin\n", stderr); std::fflush (stderr);
        editController.loadFrom (component.get());]==])
replace_checked([==[            editController.loadFrom (factory.get(), controllerCID);]==] [==[            std::fputs ("[VST3] create separate controller begin\n", stderr); std::fflush (stderr);
            editController.loadFrom (factory.get(), controllerCID);]==])
replace_checked([==[        if (! (isControllerInitialised || holder->fetchController (editController)))]==] [==[        std::fputs ("[VST3] fetch controller begin\n", stderr); std::fflush (stderr);
        if (! (isControllerInitialised || holder->fetchController (editController)))]==])
replace_checked([==[        if (! holder->isIComponentAlsoIEditController())
            editController->initialize (holder->host->getFUnknown());]==] [==[        std::fputs ("[VST3] initialize controller begin\n", stderr); std::fflush (stderr);
        if (! holder->isIComponentAlsoIEditController())
            editController->initialize (holder->host->getFUnknown());]==])
replace_checked([==[        editController->setComponentHandler (holder->host.get());]==] [==[        std::fputs ("[VST3] set component handler begin\n", stderr); std::fflush (stderr);
        editController->setComponentHandler (holder->host.get());]==])
replace_checked([==[        grabInformationObjects();]==] [==[        std::fputs ("[VST3] query processor interfaces begin\n", stderr); std::fflush (stderr);
        grabInformationObjects();]==])
replace_checked([==[        interconnectComponentAndController();]==] [==[        std::fputs ("[VST3] connect component/controller begin\n", stderr); std::fflush (stderr);
        interconnectComponentAndController();]==])
replace_checked([==[        configureParameters();
        setupIO();]==] [==[        std::fputs ("[VST3] configure parameters and IO begin\n", stderr); std::fflush (stderr);
        configureParameters();
        setupIO();]==])
replace_checked([==[        updateMidiMappings();]==] [==[        std::fputs ("[VST3] update MIDI mappings begin\n", stderr); std::fflush (stderr);
        updateMidiMappings();]==])
replace_checked([==[        parameterDispatcher.start (*editController);]==] [==[        std::fputs ("[VST3] start parameter dispatcher begin\n", stderr); std::fflush (stderr);
        parameterDispatcher.start (*editController);]==])
replace_checked([==[        if (auto result = createVST3Instance (*this, description, file))]==] [==[        std::fputs ("[VST3] create VST3 instance begin\n", stderr); std::fflush (stderr);
        if (auto result = createVST3Instance (*this, description, file))]==])
replace_checked([==[        if (midiMapping != nullptr)
            storedMidiMapping.storeMappings (*midiMapping);]==] [==[        std::fputs ("[VST3] MIDI mapping lock acquired\n", stderr); std::fflush (stderr);
        const auto* skipMapping = std::getenv ("AUDIOFX_SKIP_MIDI_MAPPING");
        if (skipMapping != nullptr && std::strcmp (skipMapping, "1") == 0)
        {
            std::fputs ("[VST3] MIDI mapping skipped by AudioFX compatibility option\n", stderr); std::fflush (stderr);
            return;
        }
        if (midiMapping != nullptr)
        {
            std::fputs ("[VST3] storeMappings begin\n", stderr); std::fflush (stderr);
            storedMidiMapping.storeMappings (*midiMapping);
            std::fputs ("[VST3] storeMappings complete\n", stderr); std::fflush (stderr);
        }
        else
        {
            std::fputs ("[VST3] no MIDI mapping interface\n", stderr); std::fflush (stderr);
        }]==])
string(FIND "${source}" "#include <cstdlib> // AudioFX R4 R2" r2_header)
if(r2_header EQUAL -1)
  set(source "#include <cstdlib> // AudioFX R4 R2\n#include <cstring>\n${source}")
endif()
file(WRITE "${path}" "${source}")
message(STATUS "AudioFX R4 VST3 diagnostic trace applied")
