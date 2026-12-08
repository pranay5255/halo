// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuricSigRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
}

contract AuricSigRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant PK = 0xA11CE;

    function _setup() private returns (AuricSigRelay relay, address user, address rogue) {
        relay = new AuricSigRelay();
        user = vm.addr(PK);
        rogue = address(0x06E6);
        address relayer = address(0xBEEF);
        relay.setRelayer(relayer, true);
        vm.deal(user, 10 ether);
        vm.prank(user);
        relay.deposit{value: 10 ether}();
    }

    function _signedReq(AuricSigRelay relay, address from) private returns (IContract.Request memory req, bytes memory sig) {
        req = IContract.Request({from: from, to: address(0x7A6), value: 1 ether, data: "", nonce: 0, deadline: block.timestamp + 1000});
        bytes32 digest = relay.requestDigest(req);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PK, digest);
        sig = abi.encode(r, s, v);
    }

    function testUnauthorizedCallerCannotExecuteValidSignedRequest() external {
        (AuricSigRelay relay, address user, address rogue) = _setup();
        (IContract.Request memory req, bytes memory sig) = _signedReq(relay, user);
        vm.prank(rogue);
        try relay.execute(req, sig) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
    }

    function testUnauthorizedAttemptLeavesStateUntouched() external {
        (AuricSigRelay relay, address user, address rogue) = _setup();
        (IContract.Request memory req, bytes memory sig) = _signedReq(relay, user);
        uint256 balanceBefore = relay.balances(user);
        vm.prank(rogue);
        try relay.execute(req, sig) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
        require(relay.nonceOf(user) == 0, "nonce consumed by unauthorized caller");
        require(relay.balances(user) == balanceBefore, "balance debited by unauthorized caller");
        require(relay.volumeOf(user) == 0, "volume credited by unauthorized caller");
        require(relay.feePot() == 0, "fee collected by unauthorized caller");
        require(address(0x7A6).balance == 0, "value forwarded by unauthorized caller");
    }
}
