#import "../Sources/PacketRecorder.h"
#import <assert.h>

// Keep the real packet loop and command sequence, replacing only the drive.
@interface FakeRecorder : PacketRecorder
@property NSMutableData *session;
@property BOOL locked, synced, trackClosed, closed, ejected;
@property NSInteger reads;
@property NSString *fault;
@end

@implementation FakeRecorder
- (NSInteger)trackAt:(NSInteger)start length:(NSInteger)blocks { return 2; }
- (void)configureIncremental {}
- (size_t)command:(uint8_t *)cdb length:(int)length buffer:(void *)buf size:(size_t)size direction:(int)dir {
    switch (cdb[0]) {
        case 0x1e:
            assert(length == 6 && self.locked != (cdb[4] == 1));
            self.locked = cdb[4] == 1;
            break;
        case 0x2a:
            assert(self.locked && !self.synced && cdb[8] == 16 && size == 32768);
            [self.session appendBytes:buf length:size];
            break;
        case 0x35:
            assert(self.session.length == 65536);
            self.synced = YES;
            break;
        case 0x5b:
            assert(self.synced && self.locked);
            if (cdb[2] == 1) self.trackClosed = YES;
            else {
                assert(cdb[2] == 2 && self.trackClosed);
                if ([self.fault isEqual:@"close"]) [NSException raise:@"close" format:@"close"];
                self.closed = YES;
            }
            break;
        case 0x28:
            assert(self.locked && dir == kSCSIDataTransfer_FromTargetToInitiator);
            if (cdb[8] == 1) {
                assert(!self.session.length && size == 2048);
                memset(buf, 0, size);
                break;
            }
            assert(self.closed && cdb[8] == 16 && size == 32768);
            assert(cdb[2] == 0 && cdb[3] == 1 && cdb[4] == 2 && cdb[5] == 16 * self.reads);
            [self.session getBytes:buf range:NSMakeRange(self.reads * size, size)];
            self.reads++;
            if (self.reads == 2) {
                if ([self.fault isEqual:@"short"]) return size - 1;
                if ([self.fault isEqual:@"mismatch"]) ((uint8_t *)buf)[size - 1] ^= 1;
            }
            break;
        case 0x1b:
            assert(!self.locked && self.closed && length == 6 && cdb[4] == 2);
            if ([self.fault isEqual:@"eject"]) [NSException raise:@"eject" format:@"eject"];
            self.ejected = YES;
            break;
        default: assert(0);
    }
    return size;
}
@end

static void runCase(NSFileHandle *file, BOOL verify, BOOL eject, NSString *fault, DWRecordStage stage) {
    FakeRecorder *drive = [FakeRecorder new];
    drive.session = [NSMutableData data];
    drive.fault = fault;
    @try {
        [drive record:file blocks:32 start:0x10200 last:123 vat:[NSMutableData dataWithLength:2048]
          verifySectors:verify eject:eject update:^(NSString *text) {}];
        assert(!fault && drive.closed && drive.ejected == eject && drive.reads == (verify ? 2 : 0));
    } @catch (NSException *error) {
        assert(fault && !drive.ejected && drive.stage == stage);
        if (stage == DWRecordStageVerifying)
            assert(drive.reads == 2 && [error.reason containsString:@"扇区"]);
        else
            assert([error.name isEqual:fault]);
    }
    assert(!drive.locked);
}

int main(void) {
    @autoreleasepool {
        FILE *tmp = tmpfile();
        assert(tmp);
        NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fileno(tmp) closeOnDealloc:NO];
        NSMutableData *image = [NSMutableData dataWithLength:65536];
        ((uint8_t *)image.mutableBytes)[65535] = 42;
        [file writeData:image];
        for (int verify = 0; verify <= 1; verify++)
            for (int eject = 0; eject <= 1; eject++)
                runCase(file, verify, eject, nil, DWRecordStageWriting);
        runCase(file, NO, YES, @"close", DWRecordStageWriting);
        runCase(file, YES, YES, @"short", DWRecordStageVerifying);
        runCase(file, YES, YES, @"mismatch", DWRecordStageVerifying);
        runCase(file, YES, YES, @"eject", DWRecordStageEjecting);
        fclose(tmp);
        puts("通过：模拟光驱写入、关闭区段、跳过读回、扇区比对、短读、内容不一致和弹出失败");
    }
}
