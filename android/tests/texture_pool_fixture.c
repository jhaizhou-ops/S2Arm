// Real production pool and allocation block are injected at marked locations.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>
typedef SRWLOCK pthread_mutex_t;
#define PTHREAD_MUTEX_INITIALIZER SRWLOCK_INIT
static void pthread_mutex_lock(pthread_mutex_t *m){AcquireSRWLockExclusive(m);}
static void pthread_mutex_unlock(pthread_mutex_t *m){ReleaseSRWLockExclusive(m);}
static struct {VkDevice d;void *dev;} g={(VkDevice)(uintptr_t)1,0};
static SRWLOCK driver_mu=SRWLOCK_INIT;
static LONG image_id;
static int live,allocated,freed,violations,allow=1,budget=4,fail_bind;
static VkMemoryRequirements requested={16384,4096,1};
static int require_dedicated,prefer_dedicated;
static struct {VkDeviceMemory memory;VkDeviceSize size;int alive;} memory_records[8192];
static struct {VkDeviceMemory memory;VkDeviceSize offset,size;int alive;} image_records[8192];
static uint32_t next_memory;
static int nvn_plat_flag(const char *name,int value){(void)name;(void)value;return allow;}
static void nvn_plat_log(int level,const char *cls,const char *text){(void)level;(void)cls;(void)text;violations++;}
static VkResult vkAllocateMemory(VkDevice device,const VkMemoryAllocateInfo *a,const VkAllocationCallbacks *cb,VkDeviceMemory *out){
 (void)device;(void)cb;AcquireSRWLockExclusive(&driver_mu);
 if(live>=budget){ReleaseSRWLockExclusive(&driver_mu);return VK_ERROR_OUT_OF_DEVICE_MEMORY;}
 uint32_t id=++next_memory;*out=(VkDeviceMemory)(uintptr_t)id;
 memory_records[id].memory=*out;memory_records[id].size=a->allocationSize;memory_records[id].alive=1;live++;allocated++;
 if(require_dedicated||prefer_dedicated){const VkMemoryDedicatedAllocateInfo *di=a->pNext;if(!di||!di->image)violations++;}
 ReleaseSRWLockExclusive(&driver_mu);return VK_SUCCESS;
}
static void vkFreeMemory(VkDevice device,VkDeviceMemory memory,const VkAllocationCallbacks *cb){
 (void)device;(void)cb;AcquireSRWLockExclusive(&driver_mu);uint32_t id=(uint32_t)(uintptr_t)memory;
 if(!id||id>=8192||!memory_records[id].alive)violations++;
 else {for(int i=1;i<=image_id;i++)if(image_records[i].alive&&image_records[i].memory==memory)violations++;memory_records[id].alive=0;live--;freed++;}
 ReleaseSRWLockExclusive(&driver_mu);
}
static void vkGetImageMemoryRequirements2(VkDevice device,const VkImageMemoryRequirementsInfo2 *info,VkMemoryRequirements2 *out){
 (void)device;(void)info;out->memoryRequirements=requested;VkMemoryDedicatedRequirements *dr=out->pNext;dr->requiresDedicatedAllocation=require_dedicated;dr->prefersDedicatedAllocation=prefer_dedicated;
}
static uint32_t s2a_vk_memory_type(void *dev,uint32_t bits,int flags,void *unused){(void)dev;(void)bits;(void)flags;(void)unused;return 0;}
static VkResult vkBindImageMemory(VkDevice device,VkImage image,VkDeviceMemory memory,VkDeviceSize offset){
 (void)device;AcquireSRWLockExclusive(&driver_mu);
 if(fail_bind){fail_bind=0;ReleaseSRWLockExclusive(&driver_mu);return VK_ERROR_OUT_OF_DEVICE_MEMORY;}
 uint32_t m=(uint32_t)(uintptr_t)memory,i=(uint32_t)(uintptr_t)image;
 if(offset%requested.alignment||offset>memory_records[m].size||requested.size>memory_records[m].size-offset)violations++;
 for(int j=1;j<=image_id;j++)if(image_records[j].alive&&image_records[j].memory==memory&&offset<image_records[j].offset+image_records[j].size&&image_records[j].offset<offset+requested.size)violations++;
 image_records[i].memory=memory;image_records[i].offset=offset;image_records[i].size=requested.size;image_records[i].alive=1;
 ReleaseSRWLockExclusive(&driver_mu);return VK_SUCCESS;
}
static void vkDestroyImage(VkDevice device,VkImage image,const VkAllocationCallbacks *cb){(void)device;(void)cb;AcquireSRWLockExclusive(&driver_mu);image_records[(uint32_t)(uintptr_t)image].alive=0;ReleaseSRWLockExclusive(&driver_mu);}
#include "nvn_vk_tex_pool.h"
struct nvn_gpu_tex_s{VkImage image;VkDeviceMemory memory;VkDeviceSize mem_size;uint32_t mem_type;struct s2a_vk_tex_allocation mem_allocation;};
/* PRODUCTION_WRAPPERS */
struct descriptor{struct{unsigned width,height;}d;};
#define NVN_GPU_E_OOM 1
static int fail(void *err,int code,const char *fmt,...){(void)err;(void)code;(void)fmt;return -1;}
static int create_texture(struct nvn_gpu_tex_s **out){
 struct nvn_gpu_tex_s *t=calloc(1,sizeof *t);t->image=(VkImage)(uintptr_t)InterlockedIncrement(&image_id);
 const struct descriptor desc={{64,64}};const struct descriptor *d=&desc;void *err=NULL;uint32_t levels=1;
/* PRODUCTION_ALLOCATION */
 *out=t;return 0;
}
static void destroy_texture(struct nvn_gpu_tex_s *t){if(t){vkDestroyImage(g.d,t->image,NULL);texmem_release(g.d,t);free(t);}}
static int failures,cases;
static void check(int ok,const char *name){cases++;if(!ok){printf("FAIL %s\n",name);failures++;}}
static DWORD WINAPI create_eight(void *arg){struct nvn_gpu_tex_s **t=arg;for(int i=0;i<8;i++)create_texture(&t[i]);return 0;}
int main(void){
 struct nvn_gpu_tex_s *t[64]={0};int base=allocated,success=0;
 for(int i=0;i<64;i++)if(!create_texture(&t[i]))success++;
 int batch_allocations=allocated-base;check(success==64&&batch_allocations==1,"64_small_images_one_driver_allocation");
 for(int i=0;i<64;i++)destroy_texture(t[i]);check(live==0,"last_release_frees_block_once");
 requested=(VkMemoryRequirements){4096,65536,1};for(int i=0;i<3;i++)create_texture(&t[i]);
 check(t[0]&&t[1]&&t[2]&&t[1]->mem_allocation.offset%65536==0&&t[2]->mem_allocation.offset%65536==0,"driver_alignment_not_fixed_4k");
 for(int i=0;i<3;i++)destroy_texture(t[i]);
 requested=(VkMemoryRequirements){16384,4096,1};for(int i=0;i<3;i++)create_texture(&t[i]);VkDeviceSize old=t[1]->mem_allocation.offset;destroy_texture(t[1]);t[1]=NULL;create_texture(&t[1]);check(t[1]&&t[1]->mem_allocation.offset==old,"released_slice_reused_without_overlap");for(int i=0;i<3;i++)destroy_texture(t[i]);
 require_dedicated=1;create_texture(&t[0]);create_texture(&t[1]);check(t[0]&&t[1]&&t[0]->memory!=t[1]->memory&&t[0]->mem_allocation.block<0,"dedicated_requirement_honored");destroy_texture(t[0]);destroy_texture(t[1]);require_dedicated=0;
 prefer_dedicated=1;create_texture(&t[0]);check(t[0]&&t[0]->mem_allocation.block<0,"dedicated_preference_honored");destroy_texture(t[0]);prefer_dedicated=0;
 allow=0;create_texture(&t[0]);create_texture(&t[1]);check(t[0]&&t[1]&&t[0]->memory!=t[1]->memory,"pool_disabled_keeps_owned_allocations");destroy_texture(t[0]);destroy_texture(t[1]);allow=1;
 create_texture(&t[0]);fail_bind=1;t[1]=NULL;int rc=create_texture(&t[1]);check(rc!=0&&!t[1]&&live==1,"bind_failure_does_not_free_sibling_memory");create_texture(&t[1]);check(t[1]&&t[1]->mem_allocation.offset==16384,"failed_bind_slice_is_reusable");destroy_texture(t[0]);destroy_texture(t[1]);
 budget=0;t[0]=NULL;rc=create_texture(&t[0]);check(rc!=0&&!t[0]&&live==0,"driver_oom_is_real_failure");budget=4;
 base=allocated;int rounds_ok=1;for(int round=0;round<20;round++){memset(t,0,sizeof t);for(int i=0;i<64;i++)if(create_texture(&t[i]))rounds_ok=0;for(int i=0;i<64;i++)destroy_texture(t[i]);if(live)rounds_ok=0;}check(rounds_ok&&allocated-base==20,"repeated_scene_lifetimes_reclaim_blocks");
 HANDLE threads[8];memset(t,0,sizeof t);for(int i=0;i<8;i++)threads[i]=CreateThread(NULL,0,create_eight,&t[i*8],0,NULL);WaitForMultipleObjects(8,threads,TRUE,INFINITE);int all=1;for(int i=0;i<64;i++)if(!t[i])all=0;check(all&&live==1,"concurrent_image_creation_has_per_image_offsets");for(int i=0;i<8;i++)CloseHandle(threads[i]);for(int i=0;i<64;i++)destroy_texture(t[i]);
 texmem_drain(g.d);check(!violations&&live==0,"no_overlap_double_free_or_live_image_free");
 printf("{\"cases\":%d,\"failures_count\":%d,\"textures_created\":%d,\"driver_allocations_first_batch\":%d,\"driver_boundary_violations\":%d}\n",cases,failures,success,batch_allocations,violations);
 return failures?1:0;
}
