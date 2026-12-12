#import "Optical.h"
#import <IOKit/scsi/SCSITaskLib.h>

// All commands run on the same exclusive optical authoring connection.
@interface PacketRecorder : NSObject
@property SCSITaskDeviceInterface **device;
@property BOOL submittedData;
@property DWRecordStage stage;
- (size_t)command:(uint8_t *)cdb length:(int)length buffer:(void *)buf size:(size_t)size direction:(int)dir;
- (void)record:(NSFileHandle *)file blocks:(NSInteger)blocks start:(NSInteger)start
          last:(NSInteger)last vat:(NSData *)vat verifySectors:(BOOL)verifySectors
         eject:(BOOL)eject update:(void (^)(NSString *))update;
@end
