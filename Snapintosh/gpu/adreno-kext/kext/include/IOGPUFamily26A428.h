// Local ABI declarations derived from the user-provided KDK 27.0 (26A428).
// Keep this generated file out of version control.
#pragma once
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOMemoryDescriptor.h>
#include <IOKit/IORangeAllocator.h>
#include <stdint.h>

struct IOFenceTransaction;
struct IOGPUAllocationInfo;
struct IOGPUChannel;
struct IOGPUClientSharedRO;
struct IOGPUCommandDescriptor;
struct IOGPUCommandQueueCommandBufferArgs;
struct IOGPUConfig;
struct IOGPUDeviceNewCommandQueueArgs;
struct IOGPUDeviceShmem;
struct IOGPUEvent;
struct IOGPUKernelCommand;
struct IOGPUNewResourceArgs;
struct IOGPUResourcePrivate;
struct IOGPUSegmentResourceListHeader;
class IOSurface;
struct IOSurfaceSharedEvent;
enum eIOGPUCommandQueuePriority : unsigned int;
struct vendevtBarrierRec;
struct vendevtCommandRec;
class IOGPUDevice;
class IOGPUObject;
class IOGPU;
class IOGPUCommandQueue;
class IOGPUEventMachine;
class IOGPUMemory;
class IOGPUMemoryMap;
class IOGPUResource;
class IOGPUSegmentResourceList;
class IOGPUSysMemory;
class IOGPUTask;

class IOGPUObject : public OSObject
{
    OSDeclareDefaultStructors(IOGPUObject)
public:
    virtual void release(int a0) const APPLE_KEXT_OVERRIDE;  // [2] 0xbaa2
    virtual int getRetainCount() const APPLE_KEXT_OVERRIDE;  // [3] 0x3607
    virtual void retain() const APPLE_KEXT_OVERRIDE;  // [4] 0x2e4a
    virtual void release() const APPLE_KEXT_OVERRIDE;  // [5] 0x3a87
    virtual void taggedRetain(void const* a0) const APPLE_KEXT_OVERRIDE;  // [9] 0x5635
    virtual void taggedRelease(void const* a0) const APPLE_KEXT_OVERRIDE;  // [10] 0xbe60
    virtual void taggedRelease(void const* a0, int a1) const APPLE_KEXT_OVERRIDE;  // [11] 0x32e5
    virtual bool init() APPLE_KEXT_OVERRIDE;  // [21] 0x4a6a
    virtual void finalize();  // [39] 0xe5b6
private:
};
static_assert(sizeof(IOGPUObject) == 0x10, "IOGPUObject ABI size");

class IOGPU : public IOService
{
    OSDeclareAbstractStructors(IOGPU)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual IOReturn configureReport(IOReportChannelList* a0, unsigned int a1, void* a2, void* a3) APPLE_KEXT_OVERRIDE;  // [137] 0xb049
    virtual IOReturn updateReport(IOReportChannelList* a0, unsigned int a1, void* a2, void* a3) APPLE_KEXT_OVERRIDE;  // [138] 0xc4b2
    virtual bool start(IOService* a0) APPLE_KEXT_OVERRIDE;  // [190] 0x3c68
    virtual void stop(IOService* a0) APPLE_KEXT_OVERRIDE;  // [191] 0xb085
    virtual IOWorkLoop * getWorkLoop() const APPLE_KEXT_OVERRIDE;  // [215] 0x638e
    virtual IOReturn newUserClient(task* a0, void* a1, unsigned int a2, IOUserClient** a3) APPLE_KEXT_OVERRIDE;  // [245] 0x808e
    virtual uint64_t totalTextureMemory() { uint64_t v; __builtin_memcpy(&v, reinterpret_cast<const char *>(this) + 0x248, sizeof v); return v; }  // [272] 0x82fa
    virtual void isIdle();  // [273] 0x4790 /* uncalled by Adreno */
    virtual IOMemoryDescriptor * getStampMemory(unsigned int* a0) = 0;  // [274] 0x80ca
    virtual void createScheduler();  // [275] 0xe608 /* uncalled by Adreno */
    virtual void newScheduler();  // [276] 0x223f /* uncalled by Adreno */
    virtual void createEventMachine();  // [277] 0xb90d /* uncalled by Adreno */
    virtual IOGPUEventMachine * newEventMachine() = 0;  // [278] 0xeb9a
    virtual void newClientSharedRO();  // [279] 0xe0db /* uncalled by Adreno */
    virtual void deleteClientSharedRO(IOGPUClientSharedRO* a0);  // [280] 0x0152 /* uncalled by Adreno */
    virtual void createDevice(task* a0, unsigned long long a1);  // [281] 0xc856 /* uncalled by Adreno */
    virtual void createSysMemory();  // [282] 0x6bd8 /* uncalled by Adreno */
    virtual void newVirtMemory();  // [283] 0xdb5c /* uncalled by Adreno */
    virtual void createMemoryMap(IOGPUTask* a0, IOGPUMemory* a1, unsigned long long a2);  // [284] 0x60b5 /* uncalled by Adreno */
    virtual void createMemoryMap(IOGPUTask* a0, IOGPUMemory* a1, unsigned long long a2, unsigned int a3);  // [285] 0x11da /* uncalled by Adreno */
    virtual void createResource(IOGPUDevice* a0, unsigned int a1);  // [286] 0x6cc2 /* uncalled by Adreno */
    virtual void createCommandDescriptor(IOGPUCommandQueue* a0, IOGPUTask* a1);  // [287] 0xde4b /* uncalled by Adreno */
    virtual void newBlockFence();  // [288] 0x419a /* uncalled by Adreno */
    virtual void scrubEvents();  // [289] 0xad55 /* uncalled by Adreno */
    virtual void resourceTypeForIOSurface(IOSurface* a0);  // [290] 0xfc87 /* uncalled by Adreno */
    virtual void createBufferMemoryDescriptorInTaskWithOptions(task* a0, unsigned int a1, unsigned long a2, unsigned long a3);  // [291] 0x41d3 /* uncalled by Adreno */
    virtual void createRestrictedRangeMapping(IOGPUDevice* a0, IOMemoryDescriptor* a1, IOGPUNewResourceArgs* a2);  // [292] 0x7dfb /* uncalled by Adreno */
    virtual IOGPUTask * createUserGPUTask(task* a0) = 0;  // [293] 0x7649
    virtual void createIOFence(IOSurface* a0, unsigned int a1, IOGPUCommandDescriptor* a2);  // [294] 0x88ae /* uncalled by Adreno */
    virtual void createIOFenceWithTransaction(IOSurface* a0, unsigned int a1, IOGPUCommandDescriptor* a2, IOFenceTransaction* a3);  // [295] 0x024b /* uncalled by Adreno */
    virtual void populateAccelConfig(IOGPUConfig* a0) = 0;  // [296] 0x4f34
    virtual void calcMaxGPUPhysicalMemoryBytes(unsigned long long a0);  // [297] 0xf922 /* uncalled by Adreno */
    virtual void calcMaxGPUPhysicalMemoryInternalBytes(unsigned long long a0);  // [298] 0x115d /* uncalled by Adreno */
    virtual bool configureDevice(IOService* a0) = 0;  // [299] 0x2d14
    virtual void teardownDevice(IOService* a0) = 0;  // [300] 0x8ffb
    virtual IOGPUTask * createKernelGPUTask() = 0;  // [301] 0xf34e
    virtual void newDevice();  // [302] 0xb80e /* uncalled by Adreno */
    virtual void newDeviceUserClient();  // [303] 0xa5af /* uncalled by Adreno */
    virtual void newSurface();  // [304] 0xecd8 /* uncalled by Adreno */
    virtual IOGPUSysMemory * newSysMemory() = 0;  // [305] 0xe021
    virtual void newVidMemory();  // [306] 0x5ce2 /* uncalled by Adreno */
    virtual IOGPUResource * newResource() = 0;  // [307] 0x3300
    virtual void newCommandDescriptor();  // [308] 0x619e /* uncalled by Adreno */
    virtual void newStatistics();  // [309] 0x15eb /* uncalled by Adreno */
    virtual IOGPUMemoryMap * newMemoryMap() = 0;  // [310] 0x7832
    virtual void createMemoryForIOSurfaceDeviceCache(IOSurface* a0);  // [311] 0xdda0 /* uncalled by Adreno */
    virtual void getMaxResourceSize();  // [312] 0x0b6f /* uncalled by Adreno */
    virtual void getMaxResourceSizeForTask(IOGPUTask* a0);  // [313] 0x9603 /* uncalled by Adreno */
    virtual void restart();  // [314] 0x0f47 /* uncalled by Adreno */
    virtual void describeDriverAllocations(IOGPUAllocationInfo* a0);  // [315] 0xe9a2 /* uncalled by Adreno */
    virtual IOGPUCommandQueue * newCommandQueue();  // [316] 0x0bd5
    virtual void ktraceStateChanged();  // [317] 0x5b35 /* uncalled by Adreno */
    virtual void newWorkQueueState() const;  // [318] 0xb16b /* uncalled by Adreno */
    virtual void createIOCommandQueue();  // [319] 0x035e /* uncalled by Adreno */
    virtual void createIOCommandBuffer();  // [320] 0x8ba6 /* uncalled by Adreno */
    void enableAccelerator();
private:
    alignas(8) uint8_t opaque[0x330 - sizeof(IOService)];
};
static_assert(sizeof(IOGPU) == 0x330, "IOGPU ABI size");

class IOGPUCommandQueue : public IOGPUObject
{
    OSDeclareDefaultStructors(IOGPUCommandQueue)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual void setCurrentDebugBufferShmem(IOGPUDeviceShmem* a0);  // [40] 0x4664 /* uncalled by Adreno */
    virtual void clientRelease();  // [41] 0xbc72 /* uncalled by Adreno */
    virtual void processSegment(IOGPUSegmentResourceList* a0, IOGPUKernelCommand const* a1, IOGPUKernelCommand const* a2, unsigned char const* a3, unsigned char const* a4, IOGPUCommandQueueCommandBufferArgs const* a5);  // [42] 0x0f69 /* uncalled by Adreno */
    virtual void processSegmentKernelCommands(IOGPUSegmentResourceList* a0, IOGPUKernelCommand const* a1, IOGPUKernelCommand const* a2, unsigned char const* a3, unsigned char const* a4, IOGPUCommandQueueCommandBufferArgs const* a5);  // [43] 0xd32a /* uncalled by Adreno */
    virtual void processSegmentKernelCommand(IOGPUSegmentResourceList* a0, IOGPUKernelCommand const* a1, IOGPUKernelCommand const* a2, unsigned char const* a3, unsigned char const* a4, IOGPUCommandQueueCommandBufferArgs const* a5);  // [44] 0x967b
    virtual void processCommandBuffer(IOGPUCommandQueueCommandBufferArgs const* a0);  // [45] 0x33b8 /* uncalled by Adreno */
    virtual void setPriority(eIOGPUCommandQueuePriority a0);  // [46] 0xaba4 /* uncalled by Adreno */
    virtual void setProtectionOptions(unsigned long long a0);  // [47] 0x4bbd /* uncalled by Adreno */
    virtual IOGPUSegmentResourceList * parseSegmentList(IOGPUDevice* a0, IOGPUSegmentResourceListHeader const* a1, IOGPUDeviceShmem* a2);  // [48] 0x3a44
    virtual void processKernelCommands(IOGPUKernelCommand const* a0, IOGPUKernelCommand const* a1);  // [49] 0x006d /* uncalled by Adreno */
    virtual void processKernelCommand(IOGPUKernelCommand const* a0, IOGPUKernelCommand const* a1);  // [50] 0xfa0f /* uncalled by Adreno */
    virtual bool init(IOGPU* a0, IOGPUDevice* a1, IOGPUDeviceNewCommandQueueArgs* a2);  // [51] 0xfcfc
    virtual void scrubEvents();  // [52] 0x3b4c /* uncalled by Adreno */
    virtual void affectedByHardwareReset(unsigned int a0) {}  // [53] 0x43af
    virtual void setSubmissionError(unsigned int a0);  // [54] 0xe135
    virtual void describeDriverAllocations(IOGPUAllocationInfo* a0) {}  // [55] 0x22db
    virtual void isOpportunisticWorkload() const;  // [56] 0x1b81 /* uncalled by Adreno */
    virtual void reclaimSegmentList(IOGPUSegmentResourceList* a0);  // [57] 0x3543 /* uncalled by Adreno */
    virtual void clientClose();  // [58] 0xe722 /* uncalled by Adreno */
    virtual void submitCommandBuffer(IOGPUCommandQueueCommandBufferArgs const* a0);  // [59] 0x9dcc /* uncalled by Adreno */
    virtual void signalSharedEvent(IOSurfaceSharedEvent* a0, unsigned long long a1);  // [60] 0x0895 /* uncalled by Adreno */
    virtual void waitSharedEvent(IOSurfaceSharedEvent* a0, unsigned long long a1, unsigned int a2);  // [61] 0x9982 /* uncalled by Adreno */
    virtual IOGPUEvent *getPreMappingBarrierEvent();  // [62] 0x962a
    virtual void mergePreMappingBarrierEvent(IOGPUEvent* a0);  // [63] 0x1896 /* uncalled by Adreno */
    virtual void schedulePostMappingWaitEvent(IOSurfaceSharedEvent* a0, unsigned long long a1, unsigned int a2);  // [64] 0xc970 /* uncalled by Adreno */
private:
    alignas(8) uint8_t opaque[0x5d0 - sizeof(IOGPUObject)];
};
static_assert(sizeof(IOGPUCommandQueue) == 0x5d0, "IOGPUCommandQueue ABI size");

class IOGPUEventMachine : public OSObject
{
    OSDeclareAbstractStructors(IOGPUEventMachine)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual bool init(IOGPU* a0, unsigned int a1, int a2);  // [39] 0xcaaf
    virtual void setStampBaseAddress(unsigned int volatile* a0);  // [40] 0xe136
    virtual unsigned int getStampOffset(int a0);  // [41] 0x372b
    virtual void writeStamp(int a0, vendevtCommandRec* a1, unsigned int a2) = 0;  // [42] 0x2b5e
    virtual void prepareBarrier(vendevtBarrierRec* a0) const = 0;  // [43] 0xf6f7
    virtual void completeBarrier(vendevtBarrierRec* a0) const = 0;  // [44] 0x8896
    virtual void writeBarrierElement(vendevtBarrierRec* a0, int a1, unsigned int a2) const = 0;  // [45] 0xdce9
    virtual void requestStampIndexForChannel(IOGPUChannel* a0, IOGPUDevice* a1);  // [46] 0x20cb /* uncalled by Adreno */
    virtual void forceCompleteStamp(int a0, unsigned int a1);  // [47] 0x1ee8 /* uncalled by Adreno */
    virtual void stop();  // [48] 0x6b3a
private:
    alignas(8) uint8_t opaque[0x1450 - sizeof(OSObject)];
};
static_assert(sizeof(IOGPUEventMachine) == 0x1450, "IOGPUEventMachine ABI size");

class IOGPUMemory : public IOGPUObject
{
    OSDeclareAbstractStructors(IOGPUMemory)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual void finalize() APPLE_KEXT_OVERRIDE;  // [39] 0xe5b6
    virtual bool init(IOGPU* a0);  // [40] 0x8fe4
    virtual uint64_t getLength() const { return memoryLength; }  // [41] 0xcf60
    virtual void createGPUMappingInTask(IOGPUTask* a0, unsigned long long a1);  // [42] 0x08bd /* uncalled by Adreno */
    virtual void createGPUMappingInTask(IOGPUTask* a0, unsigned long long a1, unsigned int a2);  // [43] 0xdd39 /* uncalled by Adreno */
    virtual void createGPUMappingInTaskAtAddressLength(IOGPUTask* a0, unsigned long long a1, unsigned long long a2, unsigned long long a3);  // [44] 0xc98e /* uncalled by Adreno */
    virtual IOReturn setPurgeable(unsigned int a0, unsigned int* a1) = 0;  // [45] 0x1786
    virtual void replace_backing_bytes(task* a0, unsigned long long a1, unsigned long long a2);  // [46] 0x1b18 /* uncalled by Adreno */
    virtual void replace_backing_ranges(task* a0, IOVirtualRange* a1, unsigned int a2, bool a3);  // [47] 0x0797 /* uncalled by Adreno */
    virtual void describeAllocation(OSDictionary* a0);  // [48] 0x4485 /* uncalled by Adreno */
    virtual IOReturn wire() = 0;  // [49] 0x2c7a
    virtual IOReturn unwire() = 0;  // [50] 0xa1ac
    virtual IOReturn wire(unsigned long long a0);  // [51] 0x8472
    virtual IOMemoryDescriptor * get_iomd_ptr() const;  // [52] 0x5223
    virtual void createGPUMappingInTaskAtAddressLengthAlignment(IOGPUTask* a0, unsigned long long a1, unsigned long long a2, unsigned long long a3, unsigned int a4);  // [53] 0xcfa6 /* uncalled by Adreno */
    virtual void commit_mappings(unsigned long long a0);  // [54] 0xb7b8 /* uncalled by Adreno */
    virtual void get_memory_descriptors(unsigned int a0, unsigned int a1, unsigned int* a2);  // [55] 0x9e41 /* uncalled by Adreno */
    virtual void update_mappings(unsigned int a0, IOMemoryDescriptor* a1, IOMemoryDescriptor* a2);  // [56] 0x7bbd /* uncalled by Adreno */
    virtual uint64_t getWiredMemoryLength() const { return memoryLength; }  // [57] 0xe7d8
private:
    alignas(8) uint8_t opaque0[0x38 - sizeof(IOGPUObject)];
    uint64_t memoryLength;
    uint8_t opaque1[0x80 - 0x40];
};
static_assert(sizeof(IOGPUMemory) == 0x80, "IOGPUMemory ABI size");

class IOGPUMemoryMap : public IOGPUObject
{
    OSDeclareAbstractStructors(IOGPUMemoryMap)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual void finalize() APPLE_KEXT_OVERRIDE;  // [39] 0xe5b6
    virtual bool init(IOGPU* a0, IOGPUTask* a1, IOGPUMemory* a2, unsigned long long a3);  // [40] 0x832e
    virtual bool init(IOGPU* a0, IOGPUTask* a1, IOGPUMemory* a2, unsigned long long a3, unsigned int a4);  // [41] 0x7585
    virtual bool matchOptionBits(unsigned long long a0) { return true; }  // [42] 0x1839
    virtual uint64_t getGPUVirtualAddress();  // [43] 0x31a9
    virtual uint64_t getGPUVirtualAddressForUserProcess();  // [44] 0x8567
    virtual uint64_t getGPUVirtualAddressLengthForUserProcess();  // [45] 0x5021
    virtual bool allocGPUVirtualAddress();  // [46] 0x96f0
    virtual bool reserveGPUVirtualAddress(unsigned long long a0, unsigned long long a1);  // [47] 0x2940
    virtual void freeGPUVirtualAddress();  // [48] 0x89eb
    virtual uint64_t getLength() const { return memory->getLength(); }  // [49] 0x50de
    virtual bool commitIntoGPUPageTable() = 0;  // [50] 0x2f93
    virtual bool commitIntoGPUPageTable(unsigned long long a0);  // [51] 0xae54
    virtual void releaseFromGPUPageTable() = 0;  // [52] 0xe5b0
    virtual void releaseFromGPUPageTable(unsigned long long a0);  // [53] 0xae87
    virtual bool updateGPUPageTable();  // [54] 0xaef7
    virtual bool updateGPUPageTable(unsigned int a0, IOMemoryDescriptor* a1, IOMemoryDescriptor* a2);  // [55] 0x34f8
private:
    alignas(8) uint8_t opaque0[0x18 - sizeof(IOGPUObject)];
    IOGPUMemory *memory;
    uint8_t opaque1[0x48 - 0x20];
};
static_assert(sizeof(IOGPUMemoryMap) == 0x48, "IOGPUMemoryMap ABI size");

class IOGPUResource : public IOGPUObject
{
    OSDeclareAbstractStructors(IOGPUResource)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual bool init(IOGPU* a0, IOGPUDevice* a1, unsigned int a2);  // [40] 0x6def
    virtual void initialize(IOGPUDevice* a0, IOGPUNewResourceArgs* a1, unsigned long long a2);  // [41] 0x33ad /* uncalled by Adreno */
    virtual void getMappingOptions(IOGPUNewResourceArgs* a0, unsigned long long a1) const;  // [42] 0x90da /* uncalled by Adreno */
    virtual void initClientShared(IOGPUClientSharedRO* a0);  // [43] 0xe092 /* uncalled by Adreno */
    virtual void termClientShared(IOGPUClientSharedRO* a0);  // [44] 0x9598 /* uncalled by Adreno */
    virtual void copyResourcePrivate(IOGPUResourcePrivate* a0);  // [45] 0xa71b /* uncalled by Adreno */
    virtual void sharedRelease(IOGPUDevice* a0);  // [46] 0xb33d /* uncalled by Adreno */
    virtual void map(unsigned long long a0);  // [47] 0x2095 /* uncalled by Adreno */
    virtual void map(unsigned long long a0, unsigned int a1);  // [48] 0xb239 /* uncalled by Adreno */
    virtual void mapAtAddressLength(unsigned long long a0, unsigned long long a1, unsigned long long a2);  // [49] 0x181a /* uncalled by Adreno */
    virtual uint64_t getMemoryAllocParameter() { return 0; }  // [50] 0x7c35
    virtual void calculateIOSurfaceDeviceCacheVRAMBytes(unsigned long long* a0) = 0;  // [51] 0x86ad
    virtual IOMemoryDescriptor * getApertureMemoryDescriptor(unsigned long long* a0) = 0;  // [52] 0xc37a
    virtual void scrubEvents();  // [53] 0xcaa7 /* uncalled by Adreno */
    virtual void unmap();  // [54] 0x0d3f /* uncalled by Adreno */
    virtual void deviceCacheSynchronize();  // [55] 0x78b4 /* uncalled by Adreno */
    virtual void deviceCacheInvalidate();  // [56] 0xa43e /* uncalled by Adreno */
private:
    alignas(8) uint8_t opaque[0xa0 - sizeof(IOGPUObject)];
};
static_assert(sizeof(IOGPUResource) == 0xa0, "IOGPUResource ABI size");

class IOGPUSegmentResourceList : public OSObject
{
    OSDeclareAbstractStructors(IOGPUSegmentResourceList)
public:
    virtual bool initWithSharedResourceList(IOGPUDevice* a0, IOGPUSegmentResourceListHeader const* a1, IOGPUDeviceShmem* a2) = 0;  // [39] 0x4320
private:
};
static_assert(sizeof(IOGPUSegmentResourceList) == 0x10, "IOGPUSegmentResourceList ABI size");

class IOGPUSysMemory : public IOGPUMemory
{
    OSDeclareDefaultStructors(IOGPUSysMemory)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual bool init(IOGPU* a0) APPLE_KEXT_OVERRIDE;  // [40] 0x8fe4
    virtual IOReturn setPurgeable(unsigned int a0, unsigned int* a1) APPLE_KEXT_OVERRIDE;  // [45] 0x1786
    virtual void replace_backing_bytes(task* a0, unsigned long long a1, unsigned long long a2) APPLE_KEXT_OVERRIDE;  // [46] 0x1b18 /* uncalled by Adreno */
    virtual void replace_backing_ranges(task* a0, IOVirtualRange* a1, unsigned int a2, bool a3) APPLE_KEXT_OVERRIDE;  // [47] 0x0797 /* uncalled by Adreno */
    virtual void describeAllocation(OSDictionary* a0) APPLE_KEXT_OVERRIDE;  // [48] 0x4485 /* uncalled by Adreno */
    virtual IOReturn wire() APPLE_KEXT_OVERRIDE;  // [49] 0x2c7a
    virtual IOReturn unwire() APPLE_KEXT_OVERRIDE;  // [50] 0xa1ac
    virtual IOMemoryDescriptor * get_iomd_ptr() const APPLE_KEXT_OVERRIDE;  // [52] 0x5223
    virtual void get_memory_descriptors(unsigned int a0, unsigned int a1, unsigned int* a2) APPLE_KEXT_OVERRIDE;  // [55] 0x9e41 /* uncalled by Adreno */
private:
    alignas(8) uint8_t opaque[0xe8 - sizeof(IOGPUMemory)];
};
static_assert(sizeof(IOGPUSysMemory) == 0xe8, "IOGPUSysMemory ABI size");

class IOGPUTask : public IOGPUObject
{
    OSDeclareDefaultStructors(IOGPUTask)
public:
    virtual void free() APPLE_KEXT_OVERRIDE;  // [22] 0xedc5
    virtual bool init(IOGPU* a0, task* a1, unsigned int a2, IORangeAllocator** a3);  // [40] 0x6804
    virtual uint64_t allocate(IOGPUMemoryMap* a0);  // [41] 0xacb5
    virtual void deallocate(IOGPUMemoryMap* a0, unsigned long long a1);  // [42] 0xaf81 /* uncalled by Adreno */
    virtual void reserve(unsigned int a0, unsigned long long a1, unsigned long long a2);  // [43] 0x866a /* uncalled by Adreno */
    virtual void describeDriverAllocations(IOGPUAllocationInfo* a0);  // [44] 0x8cd3 /* uncalled by Adreno */
private:
    alignas(8) uint8_t opaque[0x1d0 - sizeof(IOGPUObject)];
};
static_assert(sizeof(IOGPUTask) == 0x1d0, "IOGPUTask ABI size");

// Borrowed IOGPUDevice pointer: only the inherited reference-count slots are used.
class IOGPUDevice : public IOGPUObject {};
// Borrowed fence pointer. Only the native metaclass is used for OSDynamicCast.
class IOGPUEventFence : public OSObject
{
    OSDeclareDefaultStructors(IOGPUEventFence)
};
