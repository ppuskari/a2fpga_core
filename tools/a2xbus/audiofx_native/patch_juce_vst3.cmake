# Local JUCE 8.0.6 patch: retain factory class CID across host context changes.
set(path "${JUCE_ROOT}/modules/juce_audio_processors/format_types/juce_VST3PluginFormat.cpp")
file(READ "${path}" source)
string(REPLACE "\r\n" "\n" source "${source}")
string(REPLACE "const char* getSelectedCid() const { return selectedCid; }" "const Steinberg::TUID& getSelectedCid() const { return selectedCid; }" source "${source}")
function(replace_checked old new)
  string(FIND "${source}" "${new}" already)
  if(NOT already EQUAL -1)
    return()
  endif()
  string(FIND "${source}" "${old}" found)
  if(found EQUAL -1)
    message(FATAL_ERROR "AudioFX JUCE patch anchor missing: ${old}")
  endif()
  string(REPLACE "${old}" "${new}" source "${source}")
  set(source "${source}" PARENT_SCOPE)
endfunction()
replace_checked([==[        if (result.classIndex == numClasses)
            return {};

        return result;]==] [==[        if (result.classIndex == numClasses)
            return {};

        PClassInfo selected{};
        if (factory->getClassInfo (result.classIndex, &selected) != kResultOk)
            return {};
        if (toString (selected.name).trim() != desc.name
            || (getHashForRange (getNormalisedTUID (selected.cid)) != desc.uniqueId
                && getHashForRange (selected.cid) != desc.deprecatedUid))
            return {};
        std::memcpy (result.selectedCid, selected.cid, sizeof (result.selectedCid));
        return result;]==])
replace_checked([==[        return classIndex;]==] [==[        auto factory = getPluginFactory();
        if (factory == nullptr)
            return -1;
        const auto count = factory->countClasses();
        for (Steinberg::int32 i = 0; i < count; ++i)
        {
            PClassInfo info{};
            if (factory->getClassInfo (i, &info) == kResultOk
                && std::memcmp (info.cid, selectedCid, sizeof (selectedCid)) == 0)
                return i;
        }
        return count;]==])
replace_checked([==[        factory->getClassInfo (classIndex, &info);]==] [==[        if (factory->getClassInfo (getClassIndex(), &info) != kResultOk)
            return {};]==])
replace_checked([==[return isPositiveAndBelow (classIndex, factory->countClasses());]==] [==[return isPositiveAndBelow (getClassIndex(), factory->countClasses());]==])
replace_checked([==[    Steinberg::int32 classIndex{};]==] [==[    Steinberg::int32 classIndex{};
    TUID selectedCid{};
public:
    const Steinberg::TUID& getSelectedCid() const { return selectedCid; }
private:]==])
replace_checked([==[        if (! component.loadFrom (factory.get(), info.cid) || component == nullptr)]==] [==[        if (std::memcmp (info.cid, module.getSelectedCid(), sizeof (info.cid)) != 0)
            return false;

        if (! component.loadFrom (factory.get(), module.getSelectedCid()) || component == nullptr)]==])
replace_checked([==[        [[maybe_unused]] bool success = (factory->getClassInfo (classIdx, &info) == kResultOk);
        jassert (success);]==] [==[        if (factory->getClassInfo (classIdx, &info) != kResultOk
            || std::memcmp (info.cid, module.getSelectedCid(), sizeof (info.cid)) != 0)
            return;]==])
replace_checked([==[            pf3->setHostContext (host->getFUnknown());
            infoW.reset (new PClassInfoW());
            pf3->getClassInfoUnicode (classIdx, infoW.get());]==] [==[            pf3->setHostContext (host->getFUnknown());
            infoW.reset (new PClassInfoW());
            if (pf3->getClassInfoUnicode (module.getClassIndex(), infoW.get()) != kResultOk
                || std::memcmp (infoW->cid, module.getSelectedCid(), sizeof (infoW->cid)) != 0)
                infoW.reset();]==])
replace_checked([==[            pf2->getClassInfo2 (classIdx, info2.get());]==] [==[            if (pf2->getClassInfo2 (classIdx, info2.get()) != kResultOk
                || std::memcmp (info2->cid, module.getSelectedCid(), sizeof (info2->cid)) != 0)
                info2.reset();]==])
file(WRITE "${path}" "${source}")
message(STATUS "AudioFX JUCE stable VST3 CID patch applied")
