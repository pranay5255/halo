// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC721} from "../src/IContract.sol";
import {PetalStakeHarbor} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract MockCollectible is IERC721 {
    mapping(uint256 => address) private _ownerOf;
    mapping(uint256 => address) private _approved;

    function mint(address to, uint256 tokenId) external {
        _ownerOf[tokenId] = to;
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return _ownerOf[tokenId];
    }

    function approve(address to, uint256 tokenId) external {
        require(msg.sender == _ownerOf[tokenId], "not owner");
        _approved[tokenId] = to;
    }

    function transferFrom(address from, address to, uint256 tokenId) external override {
        require(_ownerOf[tokenId] == from, "wrong from");
        require(msg.sender == from || msg.sender == _approved[tokenId], "not approved");
        _ownerOf[tokenId] = to;
        _approved[tokenId] = address(0);
    }
}

contract RejectingRecipient {
    receive() external payable {
        revert("reject");
    }
}

contract PetalStakeHarborPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _deploy() private returns (PetalStakeHarbor harbor, MockCollectible nft, address manager) {
        manager = address(0xA11CE);
        nft = new MockCollectible();
        harbor = new PetalStakeHarbor(IERC721(address(nft)), manager);
    }

    function testClaimToRejectingRecipientCreatesDeferredCreditInsteadOfBlocking() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        RejectingRecipient bad = new RejectingRecipient();

        nft.mint(address(this), 1);
        nft.approve(address(harbor), 1);
        harbor.stake(1);

        vm.deal(manager, 2 ether);
        vm.prank(manager);
        harbor.fundRewards{value: 1 ether}();

        harbor.claim(payable(address(bad)));

        (uint256 grossReward, uint256 feeAmount, uint256 netPayout, uint256 deferredAmount) = harbor.previewClaim(address(this));
        require(grossReward == 0, "gross should settle to zero");
        require(feeAmount == 0, "no extra fee after defer");
        require(deferredAmount == 0.92 ether, "deferred not stored");
        require(netPayout == 0.92 ether, "net preview mismatch");
        require(harbor.pendingManagerFees() == 0.08 ether, "fee pool missing");
    }

    function testExitAndCollectWithRejectingRecipientStillReturnsNftsAndStoresDeferred() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        RejectingRecipient bad = new RejectingRecipient();

        nft.mint(address(this), 10);
        nft.mint(address(this), 11);
        nft.approve(address(harbor), 10);
        nft.approve(address(harbor), 11);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 10;
        ids[1] = 11;
        harbor.stakeBatch(ids);

        vm.deal(manager, 2 ether);
        vm.prank(manager);
        harbor.fundRewards{value: 1 ether}();

        harbor.exitAndCollect(ids, payable(address(bad)));

        require(harbor.stakedBalanceOf(address(this)) == 0, "stake count not cleared");
        require(harbor.stakerOf(10) == address(0) && harbor.stakerOf(11) == address(0), "staker not cleared");
        require(nft.ownerOf(10) == address(this) && nft.ownerOf(11) == address(this), "nfts not returned");
        (, , uint256 netPayout, uint256 deferredAmount) = harbor.previewClaim(address(this));
        require(deferredAmount == 0.95 ether, "deferred wrong");
        require(netPayout == 0.95 ether, "preview wrong");
        require(harbor.pendingManagerFees() == 0.05 ether, "fee pool wrong");
    }
}
