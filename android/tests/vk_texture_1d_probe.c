// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Synthetic device probe: a real Vulkan 1D RGBA8 image, view, clear and readback.
// This does not exercise game shaders or claim full backend/VVL coverage.
#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

static uint32_t memory_type(VkPhysicalDevice physical, uint32_t bits, VkMemoryPropertyFlags flags) {
    VkPhysicalDeviceMemoryProperties p;
    vkGetPhysicalDeviceMemoryProperties(physical, &p);
    for (uint32_t i=0; i<p.memoryTypeCount; i++)
        if ((bits & (1u<<i)) && (p.memoryTypes[i].propertyFlags & flags)==flags) return i;
    return UINT32_MAX;
}

int main(int argc, char **argv) {
    const int broad_usage = argc > 1 && !strcmp(argv[1], "--broad-usage");
    int step=0, ok=0, validation_available=0;
    VkResult error=VK_SUCCESS;
    VkInstance instance=VK_NULL_HANDLE; VkDevice device=VK_NULL_HANDLE;
    VkImage image=VK_NULL_HANDLE; VkImageView view=VK_NULL_HANDLE;
    VkDeviceMemory image_memory=VK_NULL_HANDLE, buffer_memory=VK_NULL_HANDLE;
    VkBuffer buffer=VK_NULL_HANDLE; VkCommandPool pool=VK_NULL_HANDLE;
    VkFence fence=VK_NULL_HANDLE;
#define RUN(call) do { step++; error=(call); if (error!=VK_SUCCESS) goto done; } while(0)
    uint32_t layer_count=0;
    vkEnumerateInstanceLayerProperties(&layer_count,NULL);
    VkLayerProperties *layers=calloc(layer_count?layer_count:1,sizeof *layers);
    if (layers) {
        vkEnumerateInstanceLayerProperties(&layer_count,layers);
        for (uint32_t i=0;i<layer_count;i++)
            if (!strcmp(layers[i].layerName,"VK_LAYER_KHRONOS_validation")) validation_available=1;
        free(layers);
    }
    const char *validation="VK_LAYER_KHRONOS_validation";
    VkApplicationInfo app={VK_STRUCTURE_TYPE_APPLICATION_INFO}; app.apiVersion=VK_API_VERSION_1_1;
    VkInstanceCreateInfo ic={VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO}; ic.pApplicationInfo=&app;
    ic.enabledLayerCount=validation_available?1:0;ic.ppEnabledLayerNames=validation_available?&validation:NULL;
    RUN(vkCreateInstance(&ic,NULL,&instance));
    uint32_t count=0;RUN(vkEnumeratePhysicalDevices(instance,&count,NULL));
    if (!count) { error=VK_ERROR_INITIALIZATION_FAILED;goto done; }
    VkPhysicalDevice *physical=calloc(count,sizeof *physical); if(!physical)goto done;
    error=vkEnumeratePhysicalDevices(instance,&count,physical);
    VkPhysicalDevice gpu=physical[0];free(physical);if(error!=VK_SUCCESS)goto done;
    vkGetPhysicalDeviceQueueFamilyProperties(gpu,&count,NULL);
    VkQueueFamilyProperties *families=calloc(count?count:1,sizeof *families);if(!families)goto done;
    vkGetPhysicalDeviceQueueFamilyProperties(gpu,&count,families);
    uint32_t family=UINT32_MAX;
    for(uint32_t i=0;i<count;i++) if(families[i].queueFlags&VK_QUEUE_GRAPHICS_BIT){family=i;break;}
    free(families);if(family==UINT32_MAX)goto done;
    float priority=1;
    VkDeviceQueueCreateInfo qc={VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};qc.queueFamilyIndex=family;qc.queueCount=1;qc.pQueuePriorities=&priority;
    VkDeviceCreateInfo dc={VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};dc.queueCreateInfoCount=1;dc.pQueueCreateInfos=&qc;
    RUN(vkCreateDevice(gpu,&dc,NULL,&device));VkQueue queue;vkGetDeviceQueue(device,family,0,&queue);
    VkImageCreateInfo ci={VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};ci.imageType=VK_IMAGE_TYPE_1D;ci.format=VK_FORMAT_R8G8B8A8_UNORM;
    ci.extent=(VkExtent3D){16,1,1};ci.mipLevels=1;ci.arrayLayers=1;ci.samples=VK_SAMPLE_COUNT_1_BIT;
    ci.tiling=VK_IMAGE_TILING_OPTIMAL;ci.usage=VK_IMAGE_USAGE_SAMPLED_BIT|VK_IMAGE_USAGE_TRANSFER_SRC_BIT|VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    if (broad_usage) { ci.usage|=VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT|VK_IMAGE_USAGE_STORAGE_BIT; ci.flags|=VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT; }
    RUN(vkCreateImage(device,&ci,NULL,&image));VkMemoryRequirements req;vkGetImageMemoryRequirements(device,image,&req);
    VkMemoryAllocateInfo ai={VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};ai.allocationSize=req.size;ai.memoryTypeIndex=memory_type(gpu,req.memoryTypeBits,VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    if(ai.memoryTypeIndex==UINT32_MAX)goto done;
    RUN(vkAllocateMemory(device,&ai,NULL,&image_memory));RUN(vkBindImageMemory(device,image,image_memory,0));
    VkImageViewCreateInfo vi={VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};vi.image=image;vi.viewType=VK_IMAGE_VIEW_TYPE_1D;vi.format=ci.format;
    vi.subresourceRange=(VkImageSubresourceRange){VK_IMAGE_ASPECT_COLOR_BIT,0,1,0,1};
    RUN(vkCreateImageView(device,&vi,NULL,&view));
    VkBufferCreateInfo bc={VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};bc.size=64;bc.usage=VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    RUN(vkCreateBuffer(device,&bc,NULL,&buffer));vkGetBufferMemoryRequirements(device,buffer,&req);
    ai.allocationSize=req.size;ai.memoryTypeIndex=memory_type(gpu,req.memoryTypeBits,VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT|VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    if(ai.memoryTypeIndex==UINT32_MAX)goto done;
    RUN(vkAllocateMemory(device,&ai,NULL,&buffer_memory));RUN(vkBindBufferMemory(device,buffer,buffer_memory,0));
    VkCommandPoolCreateInfo pc={VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};pc.queueFamilyIndex=family;
    RUN(vkCreateCommandPool(device,&pc,NULL,&pool));VkCommandBuffer command;
    VkCommandBufferAllocateInfo ca={VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};ca.commandPool=pool;ca.level=VK_COMMAND_BUFFER_LEVEL_PRIMARY;ca.commandBufferCount=1;
    RUN(vkAllocateCommandBuffers(device,&ca,&command));VkCommandBufferBeginInfo begin={VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    RUN(vkBeginCommandBuffer(command,&begin));
    VkImageMemoryBarrier barrier={VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};barrier.image=image;barrier.oldLayout=VK_IMAGE_LAYOUT_UNDEFINED;barrier.newLayout=VK_IMAGE_LAYOUT_GENERAL;
    barrier.srcQueueFamilyIndex=barrier.dstQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED;barrier.subresourceRange=vi.subresourceRange;barrier.dstAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT;
    vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,VK_PIPELINE_STAGE_TRANSFER_BIT,0,0,NULL,0,NULL,1,&barrier);
    VkClearColorValue color={{1,0,1,1}};vkCmdClearColorImage(command,image,VK_IMAGE_LAYOUT_GENERAL,&color,1,&vi.subresourceRange);
    barrier.oldLayout=VK_IMAGE_LAYOUT_GENERAL;barrier.srcAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT;barrier.dstAccessMask=VK_ACCESS_TRANSFER_READ_BIT;
    vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_TRANSFER_BIT,0,0,NULL,0,NULL,1,&barrier);
    VkBufferImageCopy copy={0};copy.imageSubresource=(VkImageSubresourceLayers){VK_IMAGE_ASPECT_COLOR_BIT,0,0,1};copy.imageExtent=ci.extent;
    vkCmdCopyImageToBuffer(command,image,VK_IMAGE_LAYOUT_GENERAL,buffer,1,&copy);
    VkBufferMemoryBarrier host={VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER};host.srcAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT;host.dstAccessMask=VK_ACCESS_HOST_READ_BIT;
    host.srcQueueFamilyIndex=host.dstQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED;host.buffer=buffer;host.size=VK_WHOLE_SIZE;
    vkCmdPipelineBarrier(command,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,0,NULL,1,&host,0,NULL);
    RUN(vkEndCommandBuffer(command));VkFenceCreateInfo fc={VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};RUN(vkCreateFence(device,&fc,NULL,&fence));
    VkSubmitInfo submit={VK_STRUCTURE_TYPE_SUBMIT_INFO};submit.commandBufferCount=1;submit.pCommandBuffers=&command;
    RUN(vkQueueSubmit(queue,1,&submit,fence));RUN(vkWaitForFences(device,1,&fence,VK_TRUE,5000000000ull));
    void *bytes=NULL;RUN(vkMapMemory(device,buffer_memory,0,VK_WHOLE_SIZE,0,&bytes));
    ok=1;for(int i=0;i<16;i++){const uint8_t *p=(const uint8_t*)bytes+4*i;if(p[0]!=255||p[1]!=0||p[2]!=255||p[3]!=255)ok=0;}
    vkUnmapMemory(device,buffer_memory);
done:
    if(device){vkDeviceWaitIdle(device);if(fence)vkDestroyFence(device,fence,NULL);if(pool)vkDestroyCommandPool(device,pool,NULL);if(view)vkDestroyImageView(device,view,NULL);if(image)vkDestroyImage(device,image,NULL);if(buffer)vkDestroyBuffer(device,buffer,NULL);if(image_memory)vkFreeMemory(device,image_memory,NULL);if(buffer_memory)vkFreeMemory(device,buffer_memory,NULL);vkDestroyDevice(device,NULL);}
    if(instance)vkDestroyInstance(instance,NULL);
    printf("{\"one_dimensional_gpu_readback\":%s,\"pixels_checked\":16,\"validation_layer_enabled\":%s,\"last_step\":%d,\"vk_result\":%d}\n",ok?"true":"false",validation_available?"true":"false",step,(int)error);
    return ok?0:1;
}
