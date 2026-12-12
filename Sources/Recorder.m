#import "PacketRecorder.h"
#import "OpticalService.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/scsi/SCSITaskLib.h>
#import <unistd.h>

static void check(BOOL condition, NSString *reason) {
    if (!condition)
        @throw [NSException exceptionWithName:@"DVDRecording" reason:reason userInfo:nil];
}

static uint16_t be16(const uint8_t *p) { return ((uint16_t)p[0] << 8) | p[1]; }
static uint32_t be32(const uint8_t *p) { return ((uint32_t)be16(p) << 16) | be16(p + 2); }
static void put32(uint8_t *p, uint32_t value) {
    p[0] = value >> 24;
    p[1] = value >> 16;
    p[2] = value >> 8;
    p[3] = value;
}

@implementation PacketRecorder
- (size_t)command:(uint8_t *)cdb length:(int)length buffer:(void *)buf size:(size_t)size direction:(int)dir {
    SCSITaskInterface **task = (*_device)->CreateSCSITask(_device);
    check(task != NULL, @"光驱无法创建写入请求。");
    @try {
        check((*task)->SetCommandDescriptorBlock(task, cdb, length) == kIOReturnSuccess,
              @"无法设置光驱指令。");
        if (size) {
            IOVirtualRange range = {(IOVirtualAddress)buf, size};
            check((*task)->SetScatterGatherEntries(task, &range, 1, size, dir) == kIOReturnSuccess,
                  @"无法建立光驱数据缓冲区。");
        }
        (*task)->SetTimeoutDuration(task, 240000);
        SCSI_Sense_Data sense = {0};
        SCSITaskStatus status = kSCSITaskStatus_No_Status;
        UInt64 transferred = 0;
        IOReturn result = (*task)->ExecuteTaskSync(task, &sense, &status, &transferred);
        const uint8_t *s = (const uint8_t *)&sense;
        if (result != kIOReturnSuccess || status != kSCSITaskStatus_GOOD)
            check(NO, [NSString stringWithFormat:@"光驱指令 %02X 失败（IO %08X，状态 %02X，Sense %X/%02X/%02X）。",
                                                 cdb[0], result, status, s[2] & 15, s[12], s[13]]);
        if (dir == kSCSIDataTransfer_FromInitiatorToTarget)
            check(transferred == size, @"光驱未接收完整的数据包。");
        return transferred;
    } @finally {
        (*task)->Release(task);
    }
}
- (NSInteger)trackAt:(NSInteger)start length:(NSInteger)blocks {
    uint8_t disc[34] = {0}, cdb[10] = {0x51};
    cdb[8] = sizeof(disc);
    check([self command:cdb length:10 buffer:disc size:sizeof(disc) direction:kSCSIDataTransfer_FromTargetToInitiator] >= 12 &&
              (disc[2] & 3) == 1 && !(disc[2] & 0x10),
          @"需要已经写入过、仍可追加的 DVD-R。");
    NSInteger number = disc[5] + 256 * disc[10]; // first track in open border
    check(number > 1, @"无法识别已有数据后的第一个可写轨道。");
    uint8_t info[36] = {0}, read[10] = {0x52, 1};
    put32(read + 2, (uint32_t)number);
    read[8] = sizeof(info);
    check([self command:read length:10 buffer:info size:sizeof(info) direction:kSCSIDataTransfer_FromTargetToInitiator] >= 32 && (info[7] & 1) &&
              (info[6] & 0x40) && !(info[5] & 0x20) && be32(info + 8) == start && be32(info + 12) == start &&
              be32(info + 16) >= blocks,
          @"独占光驱后的轨道地址、空白状态或可用容量与准备时不符。");
    if (info[6] & 0x80)
        check(be32(info + 24) == blocks, @"已预留的轨道与当前区段长度不一致。");
    return number;
}
- (void)configureIncremental {
    uint8_t feature[32] = {0}, config[10] = {0x46, 2, 0, 0x21};
    config[8] = sizeof(feature);
    check([self command:config length:10 buffer:feature size:sizeof(feature) direction:kSCSIDataTransfer_FromTargetToInitiator] >= 16 &&
              be16(feature + 6) == 0x11 && be16(feature + 8) == 0x21 && (feature[10] & 1),
          @"光驱当前未启用 DVD-R 顺序增量写入。");
    // MMC Write Parameters page 05h: packet write, further borders allowed,
    // Mode 1 user data, 16-sector DVD ECC packets, no test-write flag.
    uint8_t mode[256] = {0}, get[10] = {0x5a, 8, 5};
    get[7] = 1;
    size_t actual = [self command:get length:10 buffer:mode size:sizeof(mode) direction:kSCSIDataTransfer_FromTargetToInitiator];
    size_t offset = 8 + be16(mode + 6);
    check(actual >= offset + 16 && (mode[offset] & 0x3f) == 5, @"光驱未返回有效的写入参数页。");
    size_t pageSize = 2 + mode[offset + 1];
    check(pageSize >= 16 && offset + pageSize <= actual, @"光驱写入参数页不完整。");
    uint8_t params[264] = {0}, *p = params + 8;
    memcpy(p, mode + offset, pageSize);
    p[0] &= 0x7f;
    p[2] = 0x60;
    p[3] = 0xe5;
    p[4] = 8;
    p[5] = 16;
    p[8] = 0;
    put32(p + 10, 16);
    size_t n = 8 + pageSize;
    uint8_t set[10] = {0x55, 0x10};
    set[7] = n >> 8;
    set[8] = n;
    [self command:set length:10 buffer:params size:n direction:kSCSIDataTransfer_FromInitiatorToTarget];
    actual = [self command:get length:10 buffer:mode size:sizeof(mode) direction:kSCSIDataTransfer_FromTargetToInitiator];
    offset = 8 + be16(mode + 6);
    check(actual >= offset + 14 && (mode[offset + 3] & 0xc0) == 0xc0 && (mode[offset + 2] & 0x1f) == 0,
          @"光驱未接受保留后续追加能力的增量写入设置。");
}
- (void)run:(NSFileHandle *)file
     blocks:(NSInteger)blocks
      start:(NSInteger)start
       last:(NSInteger)last
        vat:(NSData *)vat
     update:(void (^)(NSString *))update {
    uint8_t previous[2048], read[10] = {0x28};
    put32(read + 2, (uint32_t)last);
    read[8] = 1;
    check([self command:read length:10 buffer:previous size:2048 direction:kSCSIDataTransfer_FromTargetToInitiator] == 2048 && vat.length == 2048 &&
              !memcmp(previous, vat.bytes, 2048),
          @"光盘已更换，旧区段的 VAT 不匹配。");
    NSInteger track = [self trackAt:start length:blocks];
    [self configureIncremental];
    uint8_t buffer[16 * 2048];
    int prior = -1;
    for (NSInteger b = 0; b < blocks; b += 16) {
        check(pread(file.fileDescriptor, buffer, sizeof(buffer), b * 2048) == sizeof(buffer),
              @"本地区段读取失败。");
        uint8_t write[10] = {0x2a};
        put32(write + 2, (uint32_t)(start + b));
        write[8] = 16;
        self.submittedData = YES;
        [self command:write length:10 buffer:buffer size:sizeof(buffer) direction:kSCSIDataTransfer_FromInitiatorToTarget];
        int percent = (int)((b + 16) * 100 / blocks);
        if (percent != prior) {
            update([NSString stringWithFormat:@"正在写入光盘 · %d%%", percent]);
            prior = percent;
        }
    }
    update(@"正在刷新光驱缓存");
    uint8_t sync[10] = {0x35};
    [self command:sync length:10 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
    update(@"正在关闭本次轨道");
    uint8_t closeTrack[10] = {0x5b, 0, 1};
    closeTrack[4] = track >> 8;
    closeTrack[5] = track;
    [self command:closeTrack length:10 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
    update(@"正在关闭本次区段");
    uint8_t closeBorder[10] = {0x5b, 0, 2};
    [self command:closeBorder length:10 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
}

- (void)verify:(NSFileHandle *)file blocks:(NSInteger)blocks start:(NSInteger)start
        update:(void (^)(NSString *))update {
    uint8_t expected[16 * 2048], actual[16 * 2048];
    uint8_t read[10] = {0x28};
    read[8] = 16;
    int prior = 0;
    update(@"正在比对新区段扇区 · 0%");
    for (NSInteger b = 0; b < blocks; b += 16) {
        check(pread(file.fileDescriptor, expected, sizeof(expected), b * 2048) == sizeof(expected),
              @"无法读取本地校验镜像。");
        put32(read + 2, (uint32_t)(start + b));
        size_t count = [self command:read length:10 buffer:actual size:sizeof(actual)
                           direction:kSCSIDataTransfer_FromTargetToInitiator];
        if (count != sizeof(actual) || memcmp(actual, expected, sizeof(actual)))
            check(NO, [NSString stringWithFormat:@"扇区 %ld–%ld 读回不完整或与本地镜像不一致。",
                                                 (long)(start + b), (long)(start + b + 15)]);
        int percent = (int)((b + 16) * 100 / blocks);
        if (percent != prior) {
            update([NSString stringWithFormat:@"正在比对新区段扇区 · %d%%", percent]);
            prior = percent;
        }
    }
}

- (void)record:(NSFileHandle *)file blocks:(NSInteger)blocks start:(NSInteger)start
          last:(NSInteger)last vat:(NSData *)vat verifySectors:(BOOL)verifySectors
         eject:(BOOL)eject update:(void (^)(NSString *))update {
    uint8_t prevent[6] = {0x1e, 0, 0, 0, 1}, allow[6] = {0x1e};
    [self command:prevent length:6 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
    @try {
        [self run:file blocks:blocks start:start last:last vat:vat update:update];
        if (verifySectors) {
            self.stage = DWRecordStageVerifying;
            [self verify:file blocks:blocks start:start update:update];
        }
        if (eject)
            self.stage = DWRecordStageEjecting;
    } @finally {
        @try {
            [self command:allow length:6 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
        } @catch (NSException *error) {
            // Preserve the original write/verification error if cleanup also fails.
            if (self.stage == DWRecordStageEjecting)
                @throw;
        }
    }
    if (eject) {
        update(@"正在弹出光盘…");
        // START STOP UNIT, LoEj=1, Start=0. Eject before macOS can remount.
        uint8_t unload[6] = {0x1b, 0, 0, 0, 2};
        [self command:unload length:6 buffer:NULL size:0 direction:kSCSIDataTransfer_NoDataTransfer];
    }
}
@end

NSString *DWRecord(NSString *bsd, NSNumber *mediaID, NSInteger start, NSInteger last, NSData *vat,
                   NSURL *image, NSInteger blocks, BOOL verifySectors, BOOL eject,
                   DWRecordStage *stage, void (^update)(NSString *)) {
    uint64_t identity = 0;
    io_service_t io = DWCopyDrive(bsd, &identity);
    IOCFPlugInInterface **plugin = NULL;
    MMCDeviceInterface **mmc = NULL;
    SCSITaskDeviceInterface **device = NULL;
    BOOL exclusive = NO;
    PacketRecorder *recorder = [PacketRecorder new];
    @try {
        check(io && identity == mediaID.unsignedLongLongValue, @"介质已更换，请刷新光盘。");
        NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:image error:nil];
        check(file && start > last && blocks > 0 && start % 16 == 0 && blocks % 16 == 0 &&
                  [file seekToEndOfFile] == (uint64_t)blocks * 2048,
              @"待刻录区段的长度或地址错误。");
        SInt32 score = 0;
        check(io &&
                  IOCreatePlugInInterfaceForService(io, kIOMMCDeviceUserClientTypeID, kIOCFPlugInInterfaceID,
                                                    &plugin, &score) == KERN_SUCCESS,
              @"找不到光驱的 MMC 刻录接口。");
        check((*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOMMCDeviceInterfaceID),
                                        (LPVOID *)&mmc) == S_OK,
              @"无法连接光驱的 MMC 接口。");
        device = (*mmc)->GetSCSITaskDeviceInterface(mmc);
        check(device && (*device)->ObtainExclusiveAccess(device) == kIOReturnSuccess,
              @"光驱正在使用中，请关闭正在读取光盘的程序。");
        exclusive = YES;
        recorder.device = device;
        [recorder record:file blocks:blocks start:start last:last vat:vat verifySectors:verifySectors
                   eject:eject update:update];
        return nil;
    } @catch (NSException *error) {
        NSString *reason = error.reason ?: @"刻录出现异常。";
        *stage = recorder.stage;
        if (recorder.stage == DWRecordStageWriting && recorder.submittedData)
            return [reason stringByAppendingString:@" 已向光驱提交数据，请重新读盘检查区段状态。"];
        return reason;
    } @finally {
        if (exclusive)
            (*device)->ReleaseExclusiveAccess(device);
        if (device)
            (*device)->Release(device);
        if (mmc)
            (*mmc)->Release(mmc);
        if (plugin)
            IODestroyPlugInInterface(plugin);
        if (io)
            IOObjectRelease(io);
    }
}
