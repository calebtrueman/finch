// SPDX-License-Identifier: MIT OR Apache-2.0
// The rules by which a VPN connects on demand: settings, which nothing in Finch acts on yet.
#import "NESettings_Finch.h"

static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }

@interface NEOnDemandRule () <NEFinchSettings>
@end
@implementation NEOnDemandRule
static const NEFinchCoded rule_coded[] = {
    {"action", "Action", "i"},
    {"DNSSearchDomainMatch", "DNSSearchDomainMatch", "NSArray NSString"},
    {"DNSServerAddressMatch", "DNSServerAddressMatch", "NSArray NSString"},
    {"interfaceTypeMatch", "InterfaceTypeMatch", "i"},
    {"SSIDMatch", "SSIDMatch", "NSArray NSString"},
    {"probeURL", "ProbeURL", "NSURL"},
};
static const char *const action_names[] = {NULL, "connect", "disconnect", "evaluate-connection", "ignore"};
static const char *const interface_names[] = {"any", "ethernet", "WiFi"};
static const NEFinchSaidField rule_said[] = {
    {"action", "action", action_names, COUNT(action_names), NEFinchSaid},
    {"DNSSearchDomainMatch", "DNSSearchDomainMatch", NULL, 0, NEFinchPrivate},
    {"DNSServerAddressMatch", "DNSServerAddressMatch", NULL, 0, NEFinchPrivate},
    {"interfaceTypeMatch", "interfaceTypeMatch", interface_names, COUNT(interface_names), NEFinchSaid},
    {"SSIDMatch", "SSIDMatch", NULL, 0, NEFinchPrivate},
    {"probeURL", "probeURL", NULL, 0, NEFinchPrivate},
};
CODING_ROOT(rule_coded)
SAYING_ROOT(rule_said)
- (instancetype)initFinchAction:(NEOnDemandRuleAction)action
{
    if ((self = [super init]))
        _action = action;
    return self;
}
- (NSString *)description
{
    NSMutableString *said = [NSMutableString string];
    [self finchSayTo:said indent:1 forLog:NO];
    return said;
}
- (BOOL)isEqual:(id)object
{
    NEOnDemandRule *other = object;
    return [other isKindOfClass:NEOnDemandRule.class] && self.action == other.action && self.interfaceTypeMatch == other.interfaceTypeMatch &&
           same(self.DNSSearchDomainMatch, other.DNSSearchDomainMatch) && same(self.DNSServerAddressMatch, other.DNSServerAddressMatch) &&
           same(self.SSIDMatch, other.SSIDMatch) && same(self.probeURL, other.probeURL);
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = self.action >= NEOnDemandRuleActionConnect && self.action <= NEOnDemandRuleActionIgnore;
    if (!valid)
        [errors addObject:@"Invalid action"];
    valid &= NEFinchAllStrings(self.DNSSearchDomainMatch, @"Invalid search domain", errors);
    return NEFinchAllStrings(self.DNSServerAddressMatch, @"Invalid DNS server", errors) && valid;
}
@end

@implementation NEOnDemandRuleConnect
- (instancetype)init { return [super initFinchAction:NEOnDemandRuleActionConnect]; }
@end
@implementation NEOnDemandRuleDisconnect
- (instancetype)init { return [super initFinchAction:NEOnDemandRuleActionDisconnect]; }
@end
@implementation NEOnDemandRuleIgnore
- (instancetype)init { return [super initFinchAction:NEOnDemandRuleActionIgnore]; }
@end

@implementation NEOnDemandRuleEvaluateConnection
static const NEFinchCoded rules_coded[] = {{"connectionRules", "Rules", "NSArray NEEvaluateConnectionRule"}};
static const NEFinchSaidField rules_said[] = {{"connectionRules", "connectionRules", NULL, 0, NEFinchSaid}};
CODING_SUB(rules_coded)
SAYING_SUB(rules_said)
- (instancetype)init { return [super initFinchAction:NEOnDemandRuleActionEvaluateConnection]; }
/* (as on macOS, one without connection rules equals nothing) */
- (BOOL)isEqual:(id)object { return [super isEqual:object] && [object isKindOfClass:self.class] && [self.connectionRules isEqual:[object connectionRules]]; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    if (!self.connectionRules) {
        [errors addObject:@"Missing connection rules"];
        return NO;
    }
    for (NEEvaluateConnectionRule *rule in self.connectionRules) {
        if (![rule isKindOfClass:NEEvaluateConnectionRule.class]) {
            [errors addObject:@"Invalid connection rules"];
            valid = NO;
        } else
            valid &= NEFinchValid(rule, errors);
    }
    return valid;
}
@end

@interface NEEvaluateConnectionRule () <NEFinchSettings>
@end
@implementation NEEvaluateConnectionRule
static const NEFinchCoded evaluate_coded[] = {
    {"action", "Action", "i"},
    {"matchDomains", "MatchDomains", "NSArray NSString"},
    {"useDNSServers", "UseDNSServers", "NSArray NSString"},
    {"probeURL", "ProbeURL", "NSURL"},
};
static const char *const evaluate_names[] = {NULL, "connect-if-needed", "never-connect"};
static const NEFinchSaidField evaluate_said[] = {
    {"action", "action", evaluate_names, COUNT(evaluate_names), NEFinchSaid},
    {"matchDomains", "matchDomains", NULL, 0, NEFinchPrivate},
    {"useDNSServers", "useDNSServers", NULL, 0, NEFinchPrivate},
    {"probeURL", "probeURL", NULL, 0, NEFinchPrivate},
};
CODING_ROOT(evaluate_coded)
SAYING_ROOT(evaluate_said)
- (instancetype)initWithMatchDomains:(NSArray<NSString *> *)domains andAction:(NEEvaluateConnectionRuleAction)action
{
    if ((self = [super init])) {
        _matchDomains = domains;
        _action = action;
    }
    return self;
}
/* (as on macOS, one without DNS servers or a probe equals nothing) */
- (BOOL)isEqual:(id)object
{
    NEEvaluateConnectionRule *other = object;
    return [other isKindOfClass:NEEvaluateConnectionRule.class] && self.action == other.action && [self.matchDomains isEqual:other.matchDomains] &&
           [self.useDNSServers isEqual:other.useDNSServers] && [self.probeURL isEqual:other.probeURL];
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = self.action == NEEvaluateConnectionRuleActionConnectIfNeeded || self.action == NEEvaluateConnectionRuleActionNeverConnect;
    if (!valid)
        [errors addObject:@"Invalid connection rule action"];
    if (!self.matchDomains.count) {
        [errors addObject:@"Missing connection rule match domains"];
        valid = NO;
    }
    valid &= NEFinchAllStrings(self.matchDomains, @"Invalid connection rule domain", errors);
    return NEFinchAllStrings(self.useDNSServers, @"Invalid connection rule required DNS server", errors) && valid;
}
@end
