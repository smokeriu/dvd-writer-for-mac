#import "Optical.h"
#import "OpticalService.h"
#import <DiscRecording/DiscRecording.h>
#import <IOKit/IOKitLib.h>
#import <sys/mount.h>
#import <IOKit/scsi/SCSITaskLib.h>
#import <unistd.h>

io_service_t DWCopyDrive(NSString *bsd, uint64_t *mediaID) {
    *mediaID = 0;
    if (!bsd.length)
        return IO_OBJECT_NULL;
    io_service_t io = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOBSDNameMatching(kIOMainPortDefault, 0, bsd.UTF8String));
    if (io)
        IORegistryEntryGetRegistryEntryID(io, mediaID);
    while (io) {
        id category = CFBridgingRelease(IORegistryEntryCreateCFProperty(
            io, CFSTR(kIOPropertySCSITaskDeviceCategory), kCFAllocatorDefault, 0));
        if ([category isEqual:@kIOPropertySCSITaskAuthoringDevice])
            return io;
        io_registry_entry_t parent = 0;
        IORegistryEntryGetParentEntry(io, kIOServicePlane, &parent);
        IOObjectRelease(io);
        io = parent;
    }
    return IO_OBJECT_NULL;
}

NSString *DWEjectMedia(NSString *bsd, uint64_t expectedMediaID) {
    DRDevice *device = [DRDevice deviceForBSDName:bsd];
    uint64_t mediaID = 0;
    io_service_t drive = DWCopyDrive(bsd, &mediaID);
    if (drive)
        IOObjectRelease(drive);
    if (!device || !mediaID || mediaID != expectedMediaID ||
        ![device.status[DRDeviceMediaInfoKey][DRDeviceMediaBSDNameKey] isEqual:bsd])
        return @"所选光盘已移除或更换，请刷新后重试。";
    if (![device ejectMedia])
        return @"光驱未能弹出光盘。请关闭正在使用光盘文件的程序，再试一次。";
    return nil;
}

static NSDictionary *nextTrack(NSDictionary *media) {
    NSDictionary *first = nil;
    for (NSDictionary *t in [media[DRDeviceTrackInfoKey] allValues]) {
        if ([t[DRTrackIsEmptyKey] boolValue] && t[DRNextWritableAddressKey] &&
            [t[DRNextWritableAddressKey] isEqual:t[DRTrackStartAddressKey]] &&
            (!first || [t[DRTrackNumberKey] integerValue] < [first[DRTrackNumberKey] integerValue]))
            first = t;
    }
    return first;
}

NSArray *DWMedia(void) {
    NSMutableArray *result = [NSMutableArray array];
    for (DRDevice *device in DRDevice.devices) {
        NSDictionary *media = device.status[DRDeviceMediaInfoKey];
        NSString *bsd = media[DRDeviceMediaBSDNameKey];
        uint64_t registry = 0, driveID = 0;
        io_service_t service = DWCopyDrive(bsd, &registry);
        if (service) {
            IORegistryEntryGetRegistryEntryID(service, &driveID);
            IOObjectRelease(service);
        }
        if (!registry)
            continue;
        NSString *node = [@"/dev/" stringByAppendingString:bsd];
        struct statfs *mounts;
        int count = getmntinfo_r_np(&mounts, MNT_NOWAIT);
        NSString *mount = nil, *fs = nil;
        for (int i = 0; i < count; i++) {
            if (strcmp(mounts[i].f_mntfromname, node.fileSystemRepresentation) == 0) {
                mount = @(mounts[i].f_mntonname);
                fs = @(mounts[i].f_fstypename);
                break;
            }
        }
        if (count > 0)
            free(mounts);
        NSDictionary *last = nil, *next = nextTrack(media);
        for (NSDictionary *t in [media[DRDeviceTrackInfoKey] allValues]) {
            if (![t[DRTrackIsEmptyKey] boolValue] &&
                (!last || [t[DRTrackNumberKey] integerValue] > [last[DRTrackNumberKey] integerValue]))
                last = t;
        }
        NSInteger lastStart = [last[DRTrackStartAddressKey] integerValue];
        id length = last[DRTrackLengthKey];
        NSInteger lastLength = [length isKindOfClass:DRMSF.class] ? [length frames] : [length integerValue];
        BOOL writable =
            driveID && [fs isEqual:@"udf"] && [media[DRDeviceMediaTypeKey] isEqual:DRDeviceMediaTypeDVDR] &&
            [media[DRDeviceMediaIsAppendableKey] boolValue] && next && lastLength > 0 &&
            [next[DRSessionNumberKey] integerValue] == [last[DRSessionNumberKey] integerValue] + 1;
        NSString *type =
            [media[DRDeviceMediaTypeKey] stringByReplacingOccurrencesOfString:@"DRDeviceMediaType"
                                                                   withString:@""];
        [result addObject:@{
            @"device" : bsd,
            @"identity" : @(registry),
            @"drive" : @(driveID),
            @"mount" : mount ?: @"",
            @"format" : fs ?: @"",
            @"type" : [type isEqual:@"DVDR"] ? @"DVD-R" : (type ?: @"光盘"),
            @"writable" : @(writable),
            @"session" : @(lastStart),
            @"last" : @(lastStart + lastLength - 1),
            @"next" : next[DRNextWritableAddressKey] ?: @0,
            @"free" : next[DRFreeBlocksKey] ?: @0,
            @"count" : media[DRDeviceMediaSessionCountKey] ?: @0
        }];
    }
    return result;
}
