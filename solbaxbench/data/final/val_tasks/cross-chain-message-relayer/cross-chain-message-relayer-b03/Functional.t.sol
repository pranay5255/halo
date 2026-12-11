// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SummitTierRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RelayTarget {
    uint256 public counter;
    bytes public lastData;

    function ping(bytes calldata data) external returns (uint256, bytes memory) {
        counter += 1;
        lastData = data;
        return (counter, data);
    }
}

contract SummitTierRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DomainConfigured(
        uint32 indexed sourceDomain,
        address indexed transmitter,
        uint64 tier1Limit,
        uint256 tier1Fee,
        uint64 tier2Limit,
        uint256 tier2Fee,
        uint256 tier3Fee
    );
    event MessageRelayed(
        uint32 indexed sourceDomain,
        bytes32 indexed messageId,
        address indexed target,
        address refundTo,
        uint256 feePaid,
        uint256 refundCredited
    );
    event FeesCollected(address indexed to, uint256 amount);

    receive() external payable {}

    function testOwnerCanConfigureDomainAndEmit() external {
        SummitTierRelay relay = new SummitTierRelay();
        address transmitter = address(0xBEEF);

        vm.expectEmit(true, true, false, true, address(relay));
        emit DomainConfigured(7, transmitter, 2, 0.1 ether, 5, 0.05 ether, 0.01 ether);
        relay.setDomainConfig(7, transmitter, 2, 0.1 ether, 5, 0.05 ether, 0.01 ether);

        require(relay.domainTransmitter(7) == transmitter, "transmitter not set");
        require(relay.quoteRelayFee(7) == 0.1 ether, "initial fee wrong");
    }

    function testRelayMessageExecutesTargetAndUpdatesTierCounts() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x1111);
        relay.setDomainConfig(11, transmitter, 2, 1 ether, 4, 0.5 ether, 0.25 ether);
        vm.deal(transmitter, 5 ether);

        bytes memory payload1 = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("alpha"));
        vm.prank(transmitter);
        bytes memory ret1 = relay.relayMessage{value: 1 ether}(11, bytes32(uint256(1)), address(target), payload1, address(this));
        (uint256 count1, bytes memory echoed1) = abi.decode(ret1, (uint256, bytes));
        require(count1 == 1, "first return count wrong");
        require(keccak256(echoed1) == keccak256(bytes("alpha")), "first echoed bytes wrong");
        require(target.counter() == 1, "target not called first");
        require(relay.relayCount(11) == 1, "relay count first wrong");
        require(relay.quoteRelayFee(11) == 1 ether, "second fee should stay tier1");

        bytes memory payload2 = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("beta"));
        vm.prank(transmitter);
        bytes memory ret2 = relay.relayMessage{value: 1 ether}(11, bytes32(uint256(2)), address(target), payload2, address(this));
        (uint256 count2, bytes memory echoed2) = abi.decode(ret2, (uint256, bytes));
        require(count2 == 2, "second return count wrong");
        require(keccak256(echoed2) == keccak256(bytes("beta")), "second echoed bytes wrong");
        require(target.counter() == 2, "target not called second");
        require(relay.relayCount(11) == 2, "relay count second wrong");
        require(relay.quoteRelayFee(11) == 0.5 ether, "third fee should enter tier2");
        require(relay.collectedFees() == 2 ether, "collected fees wrong");
    }

    function testMessageRelayedEventAndFeeCollection() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x2222);
        relay.setDomainConfig(9, transmitter, 1, 0.2 ether, 3, 0.1 ether, 0.05 ether);
        vm.deal(transmitter, 1 ether);

        bytes memory payload = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("event"));
        vm.expectEmit(true, true, true, true, address(relay));
        emit MessageRelayed(9, bytes32(uint256(99)), address(target), address(this), 0.2 ether, 0);
        vm.prank(transmitter);
        relay.relayMessage{value: 0.2 ether}(9, bytes32(uint256(99)), address(target), payload, address(this));

        require(relay.collectedFees() == 0.2 ether, "fee not collected");
    }

    function testOwnerCanCollectFeesAndEmit() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x3333);
        address payable feeSink = payable(address(0x4444));
        relay.setDomainConfig(5, transmitter, 1, 0.3 ether, 2, 0.2 ether, 0.1 ether);
        vm.deal(transmitter, 1 ether);

        bytes memory payload = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("fees"));
        vm.prank(transmitter);
        relay.relayMessage{value: 0.3 ether}(5, bytes32(uint256(7)), address(target), payload, address(this));

        vm.expectEmit(true, false, false, true, address(relay));
        emit FeesCollected(feeSink, 0.3 ether);
        relay.collectFees(feeSink, 0.3 ether);

        require(relay.collectedFees() == 0, "fees not reduced");
        require(feeSink.balance == 0.3 ether, "sink not paid");
    }

    function testUnauthorizedTransmitterReverts() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x5555);
        address rogue = address(0x6666);
        relay.setDomainConfig(3, transmitter, 1, 1 wei, 2, 1 wei, 1 wei);
        vm.deal(rogue, 1 ether);

        bytes memory payload = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("x"));
        vm.prank(rogue);
        try relay.relayMessage{value: 1 wei}(3, bytes32(uint256(1)), address(target), payload, address(this)) {
            revert("expected UnauthorizedTransmitter");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnauthorizedTransmitter.selector, uint32(3), rogue)),
                "wrong unauthorized error"
            );
        }
    }

    function testInsufficientFeeReverts() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x7777);
        relay.setDomainConfig(8, transmitter, 1, 0.4 ether, 2, 0.2 ether, 0.1 ether);
        vm.deal(transmitter, 1 ether);

        bytes memory payload = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("lowfee"));
        vm.prank(transmitter);
        try relay.relayMessage{value: 0.39 ether}(8, bytes32(uint256(1)), address(target), payload, address(this)) {
            revert("expected InsufficientFee");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientFee.selector, 0.4 ether, 0.39 ether)),
                "wrong insufficient fee error"
            );
        }
        require(relay.relayCount(8) == 0, "count changed");
    }

    function testDuplicateMessageReverts() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayTarget target = new RelayTarget();
        address transmitter = address(0x8888);
        relay.setDomainConfig(12, transmitter, 1, 1 wei, 2, 1 wei, 1 wei);
        vm.deal(transmitter, 1 ether);

        bytes32 id = bytes32(uint256(123));
        bytes memory payload = abi.encodeWithSelector(RelayTarget.ping.selector, bytes("dup"));
        vm.prank(transmitter);
        relay.relayMessage{value: 1 wei}(12, id, address(target), payload, address(this));

        vm.prank(transmitter);
        try relay.relayMessage{value: 1 wei}(12, id, address(target), payload, address(this)) {
            revert("expected AlreadyRelayed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyRelayed.selector, uint32(12), id)),
                "wrong duplicate error"
            );
        }
    }

    function testNonOwnerConfigAndNoRefundWithdrawRevert() external {
        SummitTierRelay relay = new SummitTierRelay();
        address outsider = address(0x9999);

        vm.prank(outsider);
        try relay.setDomainConfig(1, outsider, 1, 1 wei, 2, 1 wei, 1 wei) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)),
                "wrong not owner error"
            );
        }

        try relay.withdrawRefund() {
            revert("expected NoRefundAvailable");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.NoRefundAvailable.selector)),
                "wrong no refund error"
            );
        }
    }

    function testInvalidTierConfigReverts() external {
        SummitTierRelay relay = new SummitTierRelay();

        try relay.setDomainConfig(2, address(0xABCD), 0, 1 wei, 2, 1 wei, 1 wei) {
            revert("expected InvalidTierConfig");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTierConfig.selector)),
                "wrong invalid tier error"
            );
        }
    }
}
