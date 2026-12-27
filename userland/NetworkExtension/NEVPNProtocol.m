// SPDX-License-Identifier: MIT OR Apache-2.0
// The settings of a VPN's protocols: IPSec, IKEv2 and one that a provider speaks. Only settings:
// nothing in Finch carries a VPN yet, so no connection is made with them (NEVPNManager.m).
#import "NESettings_Finch.h"
#include <CommonCrypto/CommonDigest.h>

static const char *const rate_names[] = {"none", "low", "medium", "high"};

/* An identity in a keychain, as an archive has it. */
@interface NEIdentityKeychainItem : NSObject <NSSecureCoding, NSCopying, NEFinchSettings>
@property (copy) NSData *persistentReference;
@property BOOL isModernSystem;
@property int domain;
@end
@implementation NEIdentityKeychainItem
static const NEFinchCoded item_coded[] = {
    {"finchNone", "Identifier", "NSNull"},
    {"persistentReference", "PersistentReference", "NSData"},
    {"finchNone", "KeyPersistentReference", "NSNull"},
    {"isModernSystem", "IsModernSystem", "b"},
    {"domain", "Domain", "i"},
    {"finchNone", "Data", "NSNull"},
    {"finchNone", "OldItem", "NSNull"},
    {"finchNone", "AccessGroup", "NSNull"},
};
static const char *const domain_names[] = {"system"};
static const NEFinchSaidField item_said[] = {
    {"persistentReference", "persistentReference", NULL, 0, NEFinchSaid},
    {"isModernSystem", "isModernSystem", NULL, 0, NEFinchSaid},
    {"domain", "domain", domain_names, 1, NEFinchSaid}};
CODING_ROOT(item_coded)
SAYING_ROOT(item_said)
- (id)finchNone { return nil; }
- (void)setFinchNone:(id)none { (void)none; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors { return YES; }
@end

@interface NEVPNProtocol ()
@property (copy) NSUUID *identifier;
@property (copy) NSString *passwordEncryption, *finchSliceUUID;
@property (copy) NEIdentityKeychainItem *finchIdentity;
@property (copy) NSData *identityDataHash;
@property BOOL identityDataImported, disconnectOnIdle, disconnectOnUserSwitch, disconnectOnLogout;
@property int disconnectOnIdleTimeout, disconnectOnWakeTimeout;
@property (copy) NEDNSSettings *DNSSettings;
@end

/* The keychain items of an archive from macOS (a password's, a shared secret's) aren't kept: their
   references are, which is what apps give and read. */
@implementation NEVPNProtocol
@synthesize identityData = _identityData;

static const NEFinchCoded protocol_coded[] = {
    {"type", "Type", "i"},
    {"identifier", "Identifier", "NSUUID"},
    {"passwordReference", "PasswordReference", "NSData"},
    {"serverAddress", "ServerAddress", "NSString"},
    {"username", "Username", "NSString"},
    {"finchNone", "Password", "NSNull"},
    {"passwordEncryption", "PasswordEncryption", "NSString"},
    {"finchIdentity", "Identity", "NEIdentityKeychainItem"},
    {"finchIdentityData", "IdentityData", "NSData"},
    {"identityDataPassword", "IdentityDataPassword", "NSString"},
    {"finchNone", "IdentityDataPasswordKeychainItem", "NSNull"},
    {"identityDataImported", "IdentityDataImported", "b"},
    {"identityDataHash", "IdentityDataHash", "NSData"},
    {"proxySettings", "ProxySettings", "NEProxySettings"},
    {"disconnectOnIdle", "DisconnectOnIdle", "b"},
    {"disconnectOnIdleTimeout", "DisconnectOnIdleTimeout", "i"},
    {"disconnectOnSleep", "DisconnectOnSleep", "b"},
    {"disconnectOnWake", "DisconnectOnWake", "b"},
    {"disconnectOnWakeTimeout", "DisconnectOnWakeTimeout", "i"},
    {"disconnectOnUserSwitch", "DisconnectOnUserSwitch", "b"},
    {"disconnectOnLogout", "DisconnectOnLogoutKey", "b"},
    {"DNSSettings", "DNSSettings", "NEDNSSettings"},
    {"includeAllNetworks", "IncludeAllNetworks", "b"},
    {"excludeLocalNetworks", "ExcludeLocalNetworks", "b"},
    {"excludeCellularServices", "ExcludeCellularServices", "b"},
    {"excludeAPNs", "ExcludeAPNs", "b"},
    {"excludeDeviceCommunication", "ExcludeDeviceCommunication", "b"},
    {"enforceRoutes", "EnforceRoutes", "b"},
    {"extensibleSSOProvider", "ExtensibleSSOProvider", "NSString"},
    {"finchSliceUUID", "CellularSliceUUID", "NSString"},
};
static const char *const type_names[] = {"<unknown>", "ikev1", "<unknown>", "<unknown>", "plugin", "ikev2"};
static const NEFinchSaidField protocol_said[] = {
    {"type", "type", type_names, COUNT(type_names), NEFinchInternal},
    {"identifier", "identifier", NULL, 0, NEFinchInternal},
    {"serverAddress", "serverAddress", NULL, 0, NEFinchPrivate},
    {"username", "username", NULL, 0, NEFinchPrivate},
    {"passwordReference", "passwordReference", NULL, 0, NEFinchSaid},
    {"finchIdentity", "identity", NULL, 0, NEFinchInternal},
    {"finchIdentitySize", "identityData", NULL, 0, NEFinchSaid},
    {"identityDataImported", "identityDataImported", NULL, 0, NEFinchInternal},
    {"identityDataHash", "identityDataHash", NULL, 0, NEFinchInternal},
    {"identityReference", "identityReference", NULL, 0, NEFinchSaid},
    {"identityDataPassword", "identityDataPassword", NULL, 0, NEFinchPrivate},
    {"proxySettings", "proxySettings", NULL, 0, NEFinchSaid},
    {"disconnectOnSleep", "disconnectOnSleep", NULL, 0, NEFinchSaid},
    {"disconnectOnIdle", "disconnectOnIdle", NULL, 0, NEFinchInternal},
    {"disconnectOnIdleTimeout", "disconnectOnIdleTimeout", NULL, 0, NEFinchInternal},
    {"disconnectOnWake", "disconnectOnWake", NULL, 0, NEFinchInternal},
    {"disconnectOnWakeTimeout", "disconnectOnWakeTimeout", NULL, 0, NEFinchInternal},
    {"disconnectOnUserSwitch", "disconnectOnUserSwitch", NULL, 0, NEFinchInternal},
    {"disconnectOnLogout", "disconnectOnLogout", NULL, 0, NEFinchInternal},
    {"includeAllNetworks", "includeAllNetworks", NULL, 0, NEFinchSaid},
    {"excludeLocalNetworks", "excludeLocalNetworks", NULL, 0, NEFinchSaid},
    {"excludeCellularServices", "excludeCellularServices", NULL, 0, NEFinchSaid},
    {"excludeAPNs", "excludeAPNs", NULL, 0, NEFinchSaid},
    {"excludeDeviceCommunication", "excludeDeviceCommunication", NULL, 0, NEFinchSaid},
    {"enforceRoutes", "enforceRoutes", NULL, 0, NEFinchSaid},
};

- (id)finchNone { return nil; }
- (void)setFinchNone:(id)none { (void)none; }
- (NSString *)finchIdentitySize { return self.identityData ? [NSString stringWithFormat:@"%lu bytes", self.identityData.length] : nil; }
- (NSData *)finchIdentityData { return _identityData; }
- (void)setFinchIdentityData:(NSData *)data { _identityData = [data copy]; }

/* What the kinds of protocol start with; a bare one has none of it. */
- (instancetype)initFinchType:(int)type
{
    if ((self = [super init])) {
        _type = type;
        _identifier = [NSUUID new];
        _excludeCellularServices = _excludeAPNs = _excludeDeviceCommunication = YES;
    }
    return self;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { NEFinchEncode(self, coder, protocol_coded, COUNT(protocol_coded)); }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super init];
    if (!self || !NEFinchDecode(self, coder, protocol_coded, COUNT(protocol_coded)))
        return nil;
    /* (an archive from before these were there) */
    if (![self isMemberOfClass:NEVPNProtocol.class]) {
        if (![coder containsValueForKey:@"ExcludeCellularServices"]) _excludeCellularServices = YES;
        if (![coder containsValueForKey:@"ExcludeAPNs"]) _excludeAPNs = YES;
        if (![coder containsValueForKey:@"ExcludeDeviceCommunication"]) _excludeDeviceCommunication = YES;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    NEVPNProtocol *copy = [[[self class] allocWithZone:zone] init];
    NEFinchCopy(self, copy, protocol_coded, COUNT(protocol_coded));
    return copy;
}
SAYING_ROOT(protocol_said)
- (NSString *)description
{
    NSMutableString *said = [NSMutableString string];
    [self finchSayTo:said indent:1 forLog:NO];
    return said;
}

- (NSData *)identityReference { return self.finchIdentity.persistentReference; }
- (void)setIdentityReference:(NSData *)reference
{
    NEIdentityKeychainItem *item = reference ? [NEIdentityKeychainItem new] : nil;
    item.persistentReference = reference;
    self.finchIdentity = item;
}
- (NSData *)identityData { return _identityData; }
- (void)setIdentityData:(NSData *)data
{
    _identityData = [data copy];
    unsigned char hash[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, hash);
    self.identityDataHash = data ? [NSData dataWithBytes:hash length:sizeof hash] : nil;
}

- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = self.serverAddress != nil;
    if (!valid)
        [errors addObject:@"Missing server address"];
    return NEFinchValid(self.proxySettings, errors) & NEFinchValid(self.DNSSettings, errors) & valid;
}
@end

@interface NEVPNProtocolIPSec ()
@property BOOL extendedAuthPasswordPrompt;
@end
@implementation NEVPNProtocolIPSec
static const NEFinchCoded ipsec_coded[] = {
    {"authenticationMethod", "AuthenticationMethod", "i"},
    {"finchNone", "SharedSecret", "NSNull"},
    {"sharedSecretReference", "SharedSecretReference", "NSData"},
    {"localIdentifier", "LocalIdentifier", "NSString"},
    {"remoteIdentifier", "RemoteIdentifier", "NSString"},
    {"useExtendedAuthentication", "UseExtendedAuthentication", "b"},
    {"finchNone", "LegacyProposals", "NSNull"},
    {"finchNone", "LegacyExchangeMode", "NSNull"},
    {"extendedAuthPasswordPrompt", "ExtendedAuthPasswordPrompt", "b"},
};
static const char *const method_names[] = {"none", "certificate", "shared-secret"};
static const NEFinchSaidField ipsec_said[] = {
    {"authenticationMethod", "authenticationMethod", method_names, 3, NEFinchSaid},
    {"sharedSecretReference", "sharedSecretReference", NULL, 0, NEFinchSaid},
    {"localIdentifier", "localIdentifier", NULL, 0, NEFinchPrivate},
    {"remoteIdentifier", "remoteIdentifier", NULL, 0, NEFinchPrivate},
    {"useExtendedAuthentication", "useExtendedAuthentication", NULL, 0, NEFinchSaid},
    {"extendedAuthPasswordPrompt", "extendedAuthPasswordPrompt", NULL, 0, NEFinchInternal},
};
CODING_SUB(ipsec_coded)
SAYING_SUB(ipsec_said)
- (instancetype)init
{
    if ((self = [super initFinchType:1])) {
        _useExtendedAuthentication = YES;
        self.disconnectOnWake = YES;
    }
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors], isIKEv2 = self.type == 5;
    if (self.authenticationMethod == NEVPNIKEAuthenticationMethodNone && (self.type == 1 || (isIKEv2 && !self.useExtendedAuthentication))) {
        [errors addObject:@"Unsupported authenticationMethod"];
        return NO;
    }
    if (self.authenticationMethod == NEVPNIKEAuthenticationMethodCertificate && !self.identityReference && !self.identityData &&
        !(isIKEv2 && (self.useExtendedAuthentication || self.extensibleSSOProvider))) {
        [errors addObject:@"Missing identity"];
        return NO;
    }
    return valid;
}
@end

@interface NEVPNIKEv2SecurityAssociationParameters () <NEFinchSettings>
@end
@implementation NEVPNIKEv2SecurityAssociationParameters
static const NEFinchCoded association_coded[] = {
    {"encryptionAlgorithm", "EncryptionAlgorithm", "i"},
    {"integrityAlgorithm", "IntegrityAlgorithm", "i"},
    {"diffieHellmanGroup", "DiffieHellmanGroup", "i"},
    {"postQuantumKeyExchangeMethods", "PostQuantumKeyExchangeMethods", "NSArray NSNumber"},
    {"lifetimeMinutes", "LifeTime", "i"},
};
static const char *const encryption_names[] = {NULL, "DES", "3DES", "AES-128", "AES-256", "AES-128-GCM", "AES-256-GCM", "ChaCha20Poly1305"};
static const char *const integrity_names[] = {NULL, "SHA1-96", "SHA1-160", "SHA2-256", "SHA2-384", "SHA2-512"};
static const NEFinchSaidField association_said[] = {
    {"encryptionAlgorithm", "encryptionAlgorithm", encryption_names, COUNT(encryption_names), NEFinchSaid},
    {"integrityAlgorithm", "integrityAlgorithm", integrity_names, COUNT(integrity_names), NEFinchSaid},
    {"diffieHellmanGroup", "diffieHellmanGroup", NULL, 0, NEFinchSaid},
    {"postQuantumKeyExchangeMethods", "postQuantumKeyExchangeMethods", NULL, 0, NEFinchSaid},
    {"lifetimeMinutes", "lifetimeMinutes", NULL, 0, NEFinchSaid},
};
SAYING_ROOT(association_said)
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { NEFinchEncode(self, coder, association_coded, COUNT(association_coded)); }
- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super init];
    if (!self || !NEFinchDecode(self, coder, association_coded, COUNT(association_coded)))
        return nil;
    if (!_postQuantumKeyExchangeMethods)
        _postQuantumKeyExchangeMethods = @[];
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    id copy = [[[self class] allocWithZone:zone] init];
    NEFinchCopy(self, copy, association_coded, COUNT(association_coded));
    return copy;
}
- (instancetype)init
{
    if ((self = [super init])) {
        _encryptionAlgorithm = NEVPNIKEv2EncryptionAlgorithmAES256;
        _integrityAlgorithm = NEVPNIKEv2IntegrityAlgorithmSHA256;
        _diffieHellmanGroup = NEVPNIKEv2DiffieHellmanGroup14;
        _postQuantumKeyExchangeMethods = @[];
        _lifetimeMinutes = 10;
    }
    return self;
}
static NSString *name_of(NSInteger number, const char *const *names, unsigned count)
{
    return number > 0 && number < count ? @(names[number]) : [NSString stringWithFormat:@"Unknown(%ld)", (long)number];
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = YES;
    if (self.lifetimeMinutes < 10 || self.lifetimeMinutes > 1440) {
        [errors addObject:[NSString stringWithFormat:@"Invalid SA life time (%d), valid range is 10 to 1440 inclusive", self.lifetimeMinutes]];
        valid = NO;
    }
    NSInteger encryption = self.encryptionAlgorithm, integrity = self.integrityAlgorithm, group = self.diffieHellmanGroup;
    /* (macOS names an encryption it doesn't have, and calls the association valid) */
    if (encryption < NEVPNIKEv2EncryptionAlgorithmAES128 || encryption > NEVPNIKEv2EncryptionAlgorithmChaCha20Poly1305)
        [errors addObject:[NSString stringWithFormat:@"Invalid encryption algorithm (%@), valid values are AES-128, AES-256, AES-128-GCM, AES-256-GCM, and ChaCha20Poly1305",
                                                     name_of(encryption, encryption_names, COUNT(encryption_names))]];
    if (integrity < NEVPNIKEv2IntegrityAlgorithmSHA256 || integrity > NEVPNIKEv2IntegrityAlgorithmSHA512) {
        [errors addObject:[NSString stringWithFormat:@"Invalid integrity algorithm (%@), valid values are SHA2-256, SHA2-384, and SHA2-512",
                                                     name_of(integrity, integrity_names, COUNT(integrity_names))]];
        valid = NO;
    }
    if (!((group >= 14 && group <= 21) || group == 31 || group == 32)) {
        [errors addObject:[NSString stringWithFormat:@"Invalid DH group (%zd), valid values are 14-21, 31, and 32", group]];
        valid = NO;
    }
    NSArray *methods = self.postQuantumKeyExchangeMethods;
    if (methods.count > 7) {
        [errors addObject:[NSString stringWithFormat:@"Too many post-quantum KE methods (%zu > 7)", methods.count]];
        return NO;
    }
    NSMutableSet *seen = [NSMutableSet set];
    for (NSNumber *method in methods) {
        if (![method isKindOfClass:NSNumber.class]) {
            [errors addObject:@"Post-quantum KE method is not a number"];
            valid = NO;
            continue;
        }
        NSInteger number = method.integerValue;
        if (number != 0 && number != 36 && number != 37) {
            [errors addObject:[NSString stringWithFormat:@"Invalid post-quantum KE Method (%zd), valid values are 0, 36, and 37", number]];
            valid = NO;
        } else if (number && [seen containsObject:method]) {
            [errors addObject:[NSString stringWithFormat:@"Duplicated post-quantum KE method (%zd)", number]];
        }
        [seen addObject:method];
    }
    return valid;
}
@end

@interface NEVPNIKEv2PPKConfiguration () <NSSecureCoding, NEFinchSettings>
@end
@implementation NEVPNIKEv2PPKConfiguration
static const NEFinchCoded ppk_coded[] = {
    {"finchNone", "PPKKeychainItem", "NSNull"},
    {"identifier", "PPKIdentifier", "NSString"},
    {"keychainReference", "PPKReference", "NSData"},
    {"isMandatory", "PPKMandatory", "b"},
};
static const NEFinchSaidField ppk_said[] = {
    {"identifier", "identifier", NULL, 0, NEFinchPrivate},
    {"keychainReference", "keychainReference", NULL, 0, NEFinchSaid},
    {"isMandatory", "isMandatory", NULL, 0, NEFinchSaid},
};
CODING_ROOT(ppk_coded)
SAYING_ROOT(ppk_said)
- (id)finchNone { return nil; }
- (void)setFinchNone:(id)none { (void)none; }
- (instancetype)initWithIdentifier:(NSString *)identifier keychainReference:(NSData *)reference
{
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _keychainReference = [reference copy];
        _isMandatory = YES;
    }
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    if (!self.identifier.length)
        [errors addObject:@"Use of a PPK requires an identifier"];
    if (!self.keychainReference)
        [errors addObject:@"Use of a PPK requires a key"];
    return self.identifier.length && self.keychainReference;
}
@end

@interface NEVPNProtocolIKEv2 ()
@property (readwrite) NEVPNIKEv2SecurityAssociationParameters *IKESecurityAssociationParameters, *childSecurityAssociationParameters;
@property BOOL strictAlgorithmSelection, wakeForRekey, opportunisticPFS, disableInitialContact, finchFallback;
@property int natKeepAliveOffloadEnable, natKeepAliveOffloadInterval, disableMOBIKERetryOnWake;
@property long long tunnelKind;
@property (copy) NSString *providerBundleIdentifier, *pluginType;
@end
@implementation NEVPNProtocolIKEv2
static const NEFinchCoded ikev2_coded[] = {
    {"deadPeerDetectionRate", "DeadPeerDetectionRate", "i"},
    {"serverCertificateIssuerCommonName", "ServerCertificateIssuer", "NSString"},
    {"serverCertificateCommonName", "ServerCertificateCommonName", "NSString"},
    {"IKESecurityAssociationParameters", "IKESAParameters", "NEVPNIKEv2SecurityAssociationParameters"},
    {"childSecurityAssociationParameters", "ChildSAParameters", "NEVPNIKEv2SecurityAssociationParameters"},
    {"finchNone", "IKESAParametersArray", "NSNull"},
    {"finchNone", "ChildSAParametersArray", "NSNull"},
    {"strictAlgorithmSelection", "StrictAlgorithmSelection", "b"},
    {"wakeForRekey", "WakeForRekey", "b"},
    {"certificateType", "CertificateType", "i"},
    {"useConfigurationAttributeInternalIPSubnet", "UseConfigurationAttributeInternalIPSubnet", "b"},
    {"disableMOBIKE", "DisableMOBIKE", "b"},
    {"disableRedirect", "DisableRedirect", "b"},
    {"enablePFS", "EnablePFS", "b"},
    {"allowPostQuantumKeyExchangeFallback", "AllowPostQuantumKeyExchangeMethodFallback", "b"},
    {"opportunisticPFS", "OpportunisticPFS", "b"},
    {"natKeepAliveOffloadEnable", "NATKeepAliveOffloadEnable", "i"},
    {"natKeepAliveOffloadInterval", "NATKeepAliveOffloadInterval", "i"},
    {"disableMOBIKERetryOnWake", "DisableMOBIKERetryOnWake", "i"},
    {"providerBundleIdentifier", "ProviderBundleIdentifier", "NSString"},
    {"pluginType", "PluginType", "NSString"},
    {"enableRevocationCheck", "EnableRevocationCheck", "b"},
    {"strictRevocationCheck", "StrictRevocationCheck", "b"},
    {"minimumTLSVersion", "MinimumTLSVersion", "i"},
    {"maximumTLSVersion", "MaximumTLSVersion", "i"},
    {"tunnelKind", "TunnelType", "i"},
    {"disableInitialContact", "DisableInitialContact", "b"},
    {"finchFallback", "EnableFallback", "b"},
    {"mtu", "MTU", "i"},
    {"ppkConfiguration", "PPKConfiguration", "NEVPNIKEv2PPKConfiguration"},
};
static const char *const certificate_names[] = {NULL, "RSA", "ECDSA256", "ECDSA384", "ECDSA521", "Ed25519"};
static const char *const tls_names[] = {NULL, "1.0", "1.1", "1.2"};
static const NEFinchSaidField ikev2_said[] = {
    {"deadPeerDetectionRate", "deadPeerDetectionRate", rate_names, COUNT(rate_names), NEFinchSaid},
    {"serverCertificateIssuerCommonName", "serverCertificateIssuer", NULL, 0, NEFinchPrivate},
    {"serverCertificateCommonName", "serverCertificateCommonName", NULL, 0, NEFinchPrivate},
    {"IKESecurityAssociationParameters", "IKESAParameters", NULL, 0, NEFinchSaid},
    {"childSecurityAssociationParameters", "childSAParameters", NULL, 0, NEFinchSaid},
    {"strictAlgorithmSelection", "strictAlgorithmSelection", NULL, 0, NEFinchInternal},
    {"wakeForRekey", "wakeForRekey", NULL, 0, NEFinchInternal},
    {"certificateType", "certificateType", certificate_names, COUNT(certificate_names), NEFinchSaid},
    {"useConfigurationAttributeInternalIPSubnet", "useConfigurationAttributeInternalIPSubnet", NULL, 0, NEFinchSaid},
    {"disableMOBIKE", "disableMOBIKE", NULL, 0, NEFinchSaid},
    {"disableRedirect", "disableRedirect", NULL, 0, NEFinchSaid},
    {"enablePFS", "enabledPFS", NULL, 0, NEFinchSaid},
    {"opportunisticPFS", "opportunisticPFS", NULL, 0, NEFinchSaid},
    {"allowPostQuantumKeyExchangeFallback", "allowPostQuantumKeyExchangeFallback", NULL, 0, NEFinchInternal},
    {"natKeepAliveOffloadEnable", "natKeepAliveOffloadEnable", NULL, 0, NEFinchInternal},
    {"disableMOBIKERetryOnWake", "DisableMOBIKERetryOnWake", NULL, 0, NEFinchInternal},
    {"natKeepAliveOffloadInterval", "natKeepAliveOffloadInterval", NULL, 0, NEFinchInternal},
    {"enableRevocationCheck", "enableRevocationCheck", NULL, 0, NEFinchSaid},
    {"strictRevocationCheck", "strictRevocationCheck", NULL, 0, NEFinchSaid},
    {"minimumTLSVersion", "minimumTLSVersion", tls_names, COUNT(tls_names), NEFinchSaid},
    {"maximumTLSVersion", "maximumTLSVersion", tls_names, COUNT(tls_names), NEFinchSaid},
    {"finchFallback", "enableFallback", NULL, 0, NEFinchSaid},
    {"tunnelKind", "tunnelKind", NULL, 0, NEFinchSaid},
    {"disableInitialContact", "disableInitialContact", NULL, 0, NEFinchSaid},
    {"mtu", "MTU", NULL, 0, NEFinchSaid},
    {"ppkConfiguration", "PPK", NULL, 0, NEFinchSaid},
};
CODING_SUB(ikev2_coded)
SAYING_SUB(ikev2_said)
- (instancetype)init
{
    if ((self = [super init])) {
        self.type = 5;
        self.disconnectOnWake = NO;
        self.useExtendedAuthentication = NO;
        _IKESecurityAssociationParameters = [NEVPNIKEv2SecurityAssociationParameters new];
        _IKESecurityAssociationParameters.lifetimeMinutes = 60;
        _childSecurityAssociationParameters = [NEVPNIKEv2SecurityAssociationParameters new];
        _childSecurityAssociationParameters.lifetimeMinutes = 30;
        _deadPeerDetectionRate = NEVPNIKEv2DeadPeerDetectionRateMedium;
        _certificateType = NEVPNIKEv2CertificateTypeRSA;
        _tunnelKind = 1;
    }
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    valid &= NEFinchValid(self.IKESecurityAssociationParameters, errors);
    valid &= NEFinchValid(self.childSecurityAssociationParameters, errors);
    return valid & NEFinchValid(self.ppkConfiguration, errors);
}
@end

@interface NETunnelProviderProtocol ()
@property (copy) NSString *pluginType, *authenticationPluginType, *designatedRequirement;
@property (copy) NSDictionary *vendorInfo;
@property long long authenticationMethod;
@end
@implementation NETunnelProviderProtocol
#define PLIST "NSDictionary NSArray NSString NSNumber NSData"
static const NEFinchCoded provider_coded[] = {
    {"pluginType", "PluginType", "NSString"},
    {"vendorInfo", "VendorInfo", PLIST},
    {"authenticationPluginType", "AuthenticationPluginType", "NSString"},
    {"authenticationMethod", "AuthenticationMethod", "i"},
    {"providerConfiguration", "VendorConfiguration", PLIST},
    {"providerBundleIdentifier", "NEProviderBundleIdentifier", "NSString"},
    {"designatedRequirement", "DesignatedRequirement", "NSString"},
};
static const NEFinchSaidField provider_said[] = {
    {"pluginType", "pluginType", NULL, 0, NEFinchInternal},
    {"authenticationMethod", "authenticationMethod", NULL, 0, NEFinchInternal},
    {"providerConfiguration", "providerConfiguration", NULL, 0, NEFinchSaid},
    {"providerBundleIdentifier", "providerBundleIdentifier", NULL, 0, NEFinchSaid},
};
CODING_SUB(provider_coded)
SAYING_SUB(provider_said)
- (instancetype)init { return [super initFinchType:4]; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    if (self.pluginType)
        return valid;
    [errors addObject:@"Missing plugin type"];
    return NO;
}
@end
