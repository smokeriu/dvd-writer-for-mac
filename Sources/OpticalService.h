#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

// Returns a retained optical authoring service for this BSD media and its media registry ID.
io_service_t DWCopyDrive(NSString *bsd, uint64_t *mediaID);
